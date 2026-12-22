import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore
import Triggers

/// Theseus runs an applet's triggers itself, confined like every conversation in the applet; the agent skips them. Two seconds after the last
/// file dropped on an applet's windows, each approved `on: attachments` trigger gets those files: a run is a new conversation in the applet
/// with the trigger's model and effort, its prompt the trigger's text and up to 20 of the files, and one run works at a time for each
/// applet. While a run works the applet's Claude button shows it, and the panel comes up only when the run asks a question. The applet's File >
/// Triggers lists its triggers, and a trigger that waits for approval puts a card in the panel once no turn runs.
@MainActor @Observable
final class AppletTriggers {
  private struct Run {
    let folder: URL
    let trigger: String
    let session: Session
    var record: TriggerRun
    var sawWork = false
  }

  private unowned let services: AppServices
  /// The applets whose processes are connected, by folder path, whose menus and cards follow their triggers.
  private var connected: [String: URL] = [:]
  /// The working runs, by folder path.
  private var runs: [String: Run] = [:]
  @ObservationIgnored private var queues: [String: AttachmentRunQueue] = [:]
  /// Files dropped since the last runs were queued, by folder path, and the wait that queues them.
  @ObservationIgnored private var imports: [String: [String]] = [:]
  @ObservationIgnored private var settles: [String: Task<Void, Never>] = [:]
  /// What each applet's File > Triggers and card show now, by folder path, so an unchanged list is not sent again.
  @ObservationIgnored private var menus: [String: [ShellMenuItem]] = [:]
  @ObservationIgnored private var cards: [String: String] = [:]

  init(services: AppServices) { self.services = services }

  func start() { keepCurrent(self) { $0.follow() } }

  /// The applet's process connected: its trigger files are followed and its menu and button are sent.
  func connected(_ folder: URL) {
    let folder = folder.standardizedFileURL
    let files = services.files(in: folder)

    // A first scan before the watch, which only reports changes.
    files.scan(stamp: .now)
    connected[folder.path] = folder
    menus[folder.path] = nil
    services.watchProjectFiles()
    services.applets.appletProcess(of: folder)?.runner.setTriggerRunning(runs[folder.path] != nil)
  }

  /// The applet quit. Its runs and queued files go on, since they work in Theseus.
  func ended(_ folder: URL) {
    connected[folder.standardizedFileURL.path] = nil
    services.watchProjectFiles()
  }

  private func items(in folder: URL) -> [TriggerItem] { services.triggers.items(in: services.files(in: folder)) }

  /// The menus and cards of connected applets, and the end of each working run.
  private func follow() {
    for (path, folder) in connected {
      let items = items(in: folder)
      let menu = items.map(Self.menuItem)

      if menus[path] != menu {
        menus[path] = menu
        services.applets.appletProcess(of: folder)?.runner.setTriggers(menu)
      }

      let waiting = items.first { $0.state == .unapproved || $0.state == .edited }?.path ?? ""

      if cards[path] != waiting, !services.appletSessions.isRunning(folder) {
        cards[path] = waiting
        refreshCard(for: folder)
      }
    }

    for (path, run) in runs {
      if run.session.activityState.isBusy {
        if !run.sawWork { runs[path]?.sawWork = true }

        continue
      }

      // Idle before any work is the wait between the start and the prompt, unless the process is gone.
      guard run.sawWork || run.session.live?.isRunning != true else { continue }

      finish(run)
    }
  }

  private static func menuItem(_ item: TriggerItem) -> ShellMenuItem {
    switch item.state {
    case .approved: ShellMenuItem(id: item.path, title: item.name, isOn: true)
    case .paused: ShellMenuItem(id: item.path, title: item.name, subtitle: String(localized: .triggerStatePaused))
    case .pausedAll: ShellMenuItem(id: item.path, title: item.name, subtitle: String(localized: .triggerStatePausedAll))
    case .unapproved: ShellMenuItem(id: item.path, title: item.name, subtitle: String(localized: .triggerStateUnapproved))
    case .edited: ShellMenuItem(id: item.path, title: item.name, subtitle: String(localized: .triggerStateEdited))
    case .problem(let problem): ShellMenuItem(id: item.path, title: item.name, subtitle: problem.localizedDescription, isEnabled: false, help: problem.localizedDescription)
    }
  }

  /// File > Triggers: pauses or resumes an approved trigger, or opens the approval sheet for one that waits.
  func choose(_ path: String, in folder: URL) {
    guard let item = items(in: folder).first(where: { $0.path == path }) else { return }

    switch item.state {
    case .approved, .paused, .pausedAll: services.triggers.togglePaused(path)
    case .unapproved, .edited: approve(path, in: folder)
    case .problem: return
    }
  }

  private func approve(_ path: String, in folder: URL) {
    services.appletPanels.show(folder)
    services.appletPanels.panel(for: folder).triggerApproval.approveTrigger(at: path)
  }

  /// The panel's card for the first trigger that waits for approval, or none.
  func refreshCard(for folder: URL) {
    guard let panel = services.appletPanels.open(for: folder) else { return }

    let waiting = items(in: folder).first { $0.state == .unapproved || $0.state == .edited }
    let lines = waiting.map { [String(localized: .appletTriggerWaiting(name: $0.name))] } ?? []

    AppletPanelCard.show(.trigger, lines, button: String(localized: .triggerMenuApprove), in: panel) { [weak self] in
      guard let waiting else { return }

      self?.approve(waiting.path, in: folder)
    }
  }

  // MARK: Runs

  /// A file dropped on the applet's windows. The runs start once none has come for two seconds.
  func imported(_ path: String, into folder: URL) {
    let folder = folder.standardizedFileURL

    imports[folder.path, default: []].append(path)
    settles[folder.path]?.cancel()
    settles[folder.path] = Task { [weak self] in
      do {
        try await Task.sleep(for: AttachmentRunQueue.settle)
      } catch {
        return
      }

      self?.settled(folder)
    }
  }

  private func settled(_ folder: URL) {
    let paths = imports.removeValue(forKey: folder.path) ?? []

    settles[folder.path] = nil
    queues[folder.path, default: AttachmentRunQueue()].add(paths, for: attachmentTriggers(in: folder))
    next(folder)
  }

  /// The applet's approved, unpaused `on: attachments` triggers, by path.
  private func attachmentTriggers(in folder: URL) -> [String] {
    items(in: folder).filter { $0.state == .approved && $0.file?.event == .attachments }.map(\.path)
  }

  private func next(_ folder: URL) {
    guard var queue = queues[folder.path] else { return }

    let run = queue.start(approved: Set(attachmentTriggers(in: folder)))

    queues[folder.path] = queue

    guard let run else { return }

    Task { await start(run, in: folder) }
  }

  private func start(_ queued: AttachmentRunQueue.Run, in folder: URL) async {
    var record = TriggerRun(cause: .attachments, started: .now, outcome: .running)

    do {
      guard let file = items(in: folder).first(where: { $0.path == queued.trigger })?.file else { throw ToolFailure("The trigger file is gone.") }

      let attachments = queued.attachments.map { path in
        let preview = AppletAttachments.previewPath(of: path)

        return (path: path, preview: FileManager.default.fileExists(atPath: folder.appending(path: preview).path) ? preview : nil)
      }
      var settings = ConversationPickState.lastChosen

      if let model = file.model { settings.model = model }

      if let effort = file.effort { settings.effort = effort }

      // A run never asks to trust the folder; a run in an applet nobody has opened a conversation in fails instead.
      let session = try await services.workspace.start(in: folder, settings: settings, configure: GeneralSettings.configureLaunch, authorize: { try ProjectTrust.require($0) })

      record.session = session.id
      runs[folder.path] = Run(folder: folder, trigger: queued.trigger, session: session, record: record)
      save(record, for: queued.trigger)
      services.applets.appletProcess(of: folder)?.runner.setTriggerRunning(true)
      showInPanel(session, of: folder)

      guard let live = session.live else { throw ToolFailure("The run's conversation did not start.") }

      _ = try await live.send(AttachmentRunQueue.prompt(file.prompt, attachments: attachments))
    } catch {
      log.error("Trigger \(queued.trigger, privacy: .public) did not start: \(error.localizedDescription, privacy: .public)")
      record.ended = .now
      record.outcome = .failed
      record.summary = error.localizedDescription
      save(record, for: queued.trigger)

      // A conversation that started but took no prompt is closed, so it does not wait on nothing.
      if let live = runs.removeValue(forKey: folder.path)?.session.live { await live.engine.close(timeout: .seconds(2)) }

      done(folder)
    }
  }

  /// A hidden panel shows the run when it next opens; a panel in use keeps its conversation, and the run comes forward if it asks.
  private func showInPanel(_ session: Session, of folder: URL) {
    let panel = services.appletPanels.panel(for: folder)
    guard panel.window?.isVisible != true, services.windows.conversation(for: session) == nil else { return }

    panel.navigator.show(ConversationController(services: services, host: panel, session: session))
  }

  private func finish(_ run: Run) {
    let turn = run.session.transcript.turns.last
    var record = run.record

    runs[run.folder.path] = nil
    record.ended = .now
    record.outcome = run.sawWork && turn?.status != .failed ? .succeeded : .failed
    record.summary = turn?.result?.result
    save(record, for: run.trigger)
    done(run.folder)
  }

  /// The working run ended: the next one starts.
  private func done(_ folder: URL) {
    queues[folder.path]?.finish()
    services.applets.appletProcess(of: folder)?.runner.setTriggerRunning(false)
    next(folder)
  }

  private func save(_ run: TriggerRun, for path: String) {
    do {
      try services.triggers.store.recordRun(run, for: path)
    } catch {
      log.error("Run of \(path, privacy: .public) not recorded: \(error.localizedDescription, privacy: .public)")
    }
  }
}
