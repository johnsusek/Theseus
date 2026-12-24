import AppKit
import AppletHost
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import Observation
import TheseusCore
import Triggers

/// The applets' triggers, run in the agent and confined like every conversation in the applet. Two seconds after the last file dropped
/// on an applet's windows, each approved `on: attachments` trigger gets those files: a run is a new conversation in the applet with the
/// trigger's model and effort, its prompt the trigger's text and up to 20 of the files, and one run works at a time for each applet.
/// While a run works the applet's Claude button shows it, and the panel comes up only when the run asks a question. A trigger that waits
/// for approval puts a card in the panel once no turn runs.
@MainActor @Observable
final class AppletTriggers {
  private struct Run {
    let folder: URL
    let trigger: String
    let session: Session
    var record: TriggerRun
    var sawWork = false
  }

  /// One of the applet's trigger files and where it stands.
  private struct Item {
    let path: String
    let name: String
    let file: TriggerFile?
    let state: TriggerState
  }

  @ObservationIgnored private unowned let agent: AppletAgent
  /// The working runs, by applet folder.
  private var runs: [URL: Run] = [:]
  @ObservationIgnored private var queues: [URL: AttachmentRunQueue] = [:]
  /// Files dropped since the last runs were queued, by applet folder, and the wait that queues them.
  @ObservationIgnored private var imports: [URL: [String]] = [:]
  @ObservationIgnored private var settles: [URL: Task<Void, Never>] = [:]

  init(agent: AppletAgent) { self.agent = agent }

  private var host: DockHost { agent.host }

  /// The sessions of the working runs, which stay running while idle.
  var runningSessions: [Session] { runs.values.map(\.session) }

  func start() { keepCurrent(self) { $0.follow() } }

  /// The applet's process connected, so its Claude button shows whether a run works.
  func connected(_ folder: URL) { setRunning(runs[folder] != nil, in: folder) }

  private func items(in folder: URL) -> [Item] {
    guard let registry = host.registry() else { return [] }

    return TriggerFile.files(in: folder).map { url in
      do {
        let read = try TriggerFile.read(url)

        return Item(path: url.path, name: read.file.name, file: read.file, state: registry.state(of: url.path, hash: read.hash))
      } catch let problem as TriggerFile.Problem {
        return Item(path: url.path, name: url.deletingPathExtension().lastPathComponent, file: nil, state: .problem(problem))
      } catch {
        return Item(path: url.path, name: url.deletingPathExtension().lastPathComponent, file: nil, state: .problem(.unreadable))
      }
    }
  }

  /// The end of each working run.
  private func follow() {
    for (folder, run) in runs {
      if run.session.activityState.isBusy {
        if !run.sawWork { runs[folder]?.sawWork = true }

        continue
      }

      // Idle before any work is the wait between the start and the prompt, unless the process is gone.
      guard run.sawWork || run.session.live?.isRunning != true else { continue }

      finish(run)
    }
  }

  /// Opens the approval sheet for a trigger that waits, from the panel's card or the applet's File > Triggers.
  func approve(_ path: String, in folder: URL) {
    agent.panels.show(folder)

    guard let window = agent.panels.open(for: folder)?.window else { return }

    TriggerApprovalSheet.ask(path, on: window, store: host.triggerStore) { [weak self] in self?.refreshCard(for: folder) }
  }

  /// The panel's card for the first trigger that waits for approval, or none while a turn runs in the applet.
  func refreshCard(for folder: URL) {
    guard let window = agent.panels.open(for: folder)?.window else { return }

    let waiting = agent.sessions.isRunning(folder) ? nil : items(in: folder).first { $0.state == .unapproved || $0.state == .edited }
    let lines = waiting.map { [String(localized: .appletTriggerWaiting(name: $0.name))] } ?? []

    AppletPanelCard.show(.trigger, lines, button: String(localized: .triggerMenuApprove), in: window) { [weak self] in
      guard let waiting else { return }

      self?.approve(waiting.path, in: folder)
    }
  }

  // MARK: Runs

  /// A file dropped on the applet's windows. The runs start once none has come for two seconds.
  func imported(_ path: String, into folder: URL) {
    imports[folder, default: []].append(path)
    settles[folder]?.cancel()
    settles[folder] = Task { [weak self] in
      do {
        try await Task.sleep(for: AttachmentRunQueue.settle)
      } catch {
        return
      }

      self?.settled(folder)
    }
  }

  private func settled(_ folder: URL) {
    let paths = imports.removeValue(forKey: folder) ?? []

    settles[folder] = nil
    queues[folder, default: AttachmentRunQueue()].add(paths, for: attachmentTriggers(in: folder))
    next(folder)
  }

  /// The applet's approved, unpaused `on: attachments` triggers, by path.
  private func attachmentTriggers(in folder: URL) -> [String] {
    items(in: folder).filter { $0.state == .approved && $0.file?.event == .attachments }.map(\.path)
  }

  private func next(_ folder: URL) {
    guard var queue = queues[folder] else { return }

    let run = queue.start(approved: Set(attachmentTriggers(in: folder)))

    queues[folder] = queue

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

      let session = try await agent.workspace.start(in: folder, settings: settings, configure: SessionOptions.configureLaunch)

      record.session = session.id
      runs[folder] = Run(folder: folder, trigger: queued.trigger, session: session, record: record)
      save(record, for: queued.trigger)
      setRunning(true, in: folder)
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
      if let live = runs.removeValue(forKey: folder)?.session.live { await live.engine.close(timeout: .seconds(2)) }

      done(folder)
    }
  }

  /// A hidden panel shows the run when it next opens; a panel in use keeps its conversation, and the run comes forward if it asks.
  private func showInPanel(_ session: Session, of folder: URL) {
    let panel = agent.panels.panel(for: folder)
    guard panel.window?.isVisible != true else { return }

    panel.show(panel.conversation(for: session))
  }

  private func finish(_ run: Run) {
    let turn = run.session.transcript.turns.last
    var record = run.record

    runs[run.folder] = nil
    record.ended = .now
    record.outcome = run.sawWork && turn?.status != .failed ? .succeeded : .failed
    record.summary = turn?.result?.result
    save(record, for: run.trigger)
    done(run.folder)
  }

  /// The working run ended: the next one starts.
  private func done(_ folder: URL) {
    queues[folder]?.finish()
    setRunning(false, in: folder)
    next(folder)
  }

  private func setRunning(_ running: Bool, in folder: URL) {
    do {
      try host.setTriggerRunning(AppletBundle.id(of: folder), running)
    } catch {
      log.error("Trigger state of \(folder.path, privacy: .public) not shown: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func save(_ run: TriggerRun, for path: String) {
    do {
      try host.triggerStore.recordRun(run, for: path)
    } catch {
      log.error("Run of \(path, privacy: .public) not recorded: \(error.localizedDescription, privacy: .public)")
    }
  }
}
