import AppKit
import ConversationKit
import Observation
import TheseusCore
import TheseusUI

/// A project window's dev servers and tasks, for the project of the conversation on screen. The Servers menu, the toolbar's Run pulldown,
/// the bottom panel and each job's own menu act through it; swapping conversations swaps the project and stops nothing.
@MainActor
@Observable
final class WindowServers: NSObject, NSMenuItemValidation, NSMenuDelegate {
  private(set) var project: URL?
  @ObservationIgnored weak var window: NSWindow?
  /// Where Show Log opens a server's output.
  @ObservationIgnored weak var panel: BottomPanel?
  @ObservationIgnored private weak var conversation: ConversationController?
  @ObservationIgnored private let runner: PreviewServers

  var offer: PreviewServers.Offer { project.flatMap { runner.offers[$0] } ?? .init() }

  /// Launch configurations, tasks, then jobs still running after their configuration was removed.
  var entries: [Entry] {
    guard let project else { return [] }

    let runs = runner.runs.filter { $0.project == project }
    let latest = Dictionary(runs.map { ($0.job, $0) }, uniquingKeysWith: { _, recent in recent })
    let offer = offer
    var seen: Set<PreviewServers.JobID> = []
    var entries: [Entry] = []

    for configuration in offer.configurations {
      let id = PreviewServers.JobID.server(configuration.name)
      guard seen.insert(id).inserted else { continue }

      entries.append(Entry(id: id, run: latest[id], configured: true, configuredAddress: configuration.address, configuredCommand: configuration.command))
    }

    for task in offer.tasks {
      let id = PreviewServers.JobID.task(task.name)
      guard seen.insert(id).inserted else { continue }

      entries.append(Entry(id: id, run: latest[id], configured: true, configuredAddress: nil, configuredCommand: task.command))
    }

    for run in runs where run.isRunning && seen.insert(run.job).inserted {
      entries.append(Entry(id: run.job, run: run, configured: false, configuredAddress: nil, configuredCommand: nil))
    }

    return entries
  }

  var latest: [PreviewServers.Run] { entries.compactMap(\.run) }

  var activity: ServerActivity { ServerActivity(servers: latest) }

  init(runner: PreviewServers) { self.runner = runner }

  /// Shows the servers of `conversation`'s project, whose Viewer opens a running server's page. A project made by name alone shows none.
  func show(_ project: URL, for conversation: ConversationController) {
    self.conversation = conversation
    let key = project.standardizedFileURL
    guard key != self.project, !isFolderless(key) else { return }

    if let previous = self.project { runner.unwatch(previous) }

    self.project = key
    runner.watch(key)
  }

  /// The window closed, so its project no longer needs watching for it.
  func close() {
    guard let project else { return }

    runner.unwatch(project)
    self.project = nil
  }

  func run(_ job: PreviewServers.JobID) -> PreviewServers.Run? { project.flatMap { runner.run(job, in: $0) } }

  // MARK: Running

  /// Opens a running server's page, shows a running task's log, and starts anything that is not running.
  func activate(_ job: PreviewServers.JobID) {
    guard let run = run(job), run.isRunning else { return toggle(job) }

    if job.isTask { return panel?.showLog(job) ?? () }

    openPage(run)
  }

  func toggle(_ job: PreviewServers.JobID) {
    if let run = run(job), run.isRunning { return runner.stop(run) }

    Task { await start(job) }
  }

  /// A server opens its page and a task opens its log. A start failure opens the log or, if no run was created, a sheet.
  /// A task asks for its values first, unless `values` has them.
  private func start(_ job: PreviewServers.JobID, values: [String: String]? = nil) async {
    guard let project else { return }

    // A start already in progress is shared.
    let previous = runner.run(job, in: project).flatMap { $0.isRunning ? nil : $0 }

    do {
      let run: PreviewServers.Run

      switch job {
      case .server(let name): run = try await runner.start(name, in: project)
      case .task(let name):
        var values = values

        if values == nil { values = try await askTaskValues(name, in: project, on: window) }

        guard let values else { return }

        run = try await runner.runTask(name, in: project, values: values)
      }

      guard self.project == project else { return }

      if job.isTask { panel?.showLog(job) } else { openPage(run) }
    } catch {
      guard self.project == project else { return }
      guard let run = runner.run(job, in: project), run !== previous else {
        return await report(String(localized: .serverStartFailed(server: job.name)), error.localizedDescription)
      }

      if run.startFailure != nil { panel?.showLog(job) }
    }
  }

  private func report(_ title: String, _ text: String) async {
    guard let window else { return }

    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    _ = await alert.beginSheetModal(for: window)
  }

  /// Opens a running server's page in the shown conversation's Viewer, where that server already shows or as a new page.
  private func openPage(_ run: PreviewServers.Run) {
    if let url = run.url { conversation?.showInViewer(.page(url.absoluteString)) }
  }

  // MARK: Commands

  private func job(_ sender: NSMenuItem) -> PreviewServers.JobID? { sender.representedObject as? PreviewServers.JobID }

  private func run(_ sender: NSMenuItem) -> PreviewServers.Run? { job(sender).flatMap { run($0) } }

  /// An idle server's menu item. A menu left open can be stale, so one that runs by now stays as it is.
  @objc func startServer(_ sender: NSMenuItem) {
    guard let job = job(sender), run(sender)?.isRunning != true else { return }

    Task { await start(job) }
  }

  @objc func stopServer(_ sender: NSMenuItem) {
    if let server = run(sender) { runner.stop(server) }
  }

  @objc func restartServer(_ sender: NSMenuItem) {
    guard let server = run(sender) else { return }

    Task {
      var values: [String: String]?

      // Asked before the stop, so Cancel leaves the task running.
      if server.job.isTask {
        do {
          values = try await askTaskValues(server.name, in: server.project, on: window)
        } catch {
          return await report(String(localized: .serverStartFailed(server: server.name)), error.localizedDescription)
        }

        guard values != nil else { return }
      }

      runner.stop(server)
      await runner.wait(for: server, limit: .seconds(10))
      guard project == server.project else { return }

      await start(server.job, values: values)
    }
  }

  @objc func openServerPage(_ sender: NSMenuItem) {
    if let server = run(sender) { openPage(server) }
  }

  @objc func copyServerAddress(_ sender: NSMenuItem) {
    if let host = entries.first(where: { $0.id == job(sender) })?.host { copyToPasteboard(host) }
  }

  @objc func showJobLog(_ sender: NSMenuItem) {
    if let job = job(sender) { panel?.showLog(job) }
  }

  @objc func stopAllServers(_ sender: Any?) {
    if let project { runner.stopAll(in: project) }
  }

  @objc func showLaunchFileProblem(_ sender: Any?) {
    guard let problem = offer.problem else { return }

    Task { await report(String(localized: .serverProblemTitle), problem) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    menuItem.action != #selector(stopAllServers(_:)) || latest.contains(where: \.isRunning)
  }

  // MARK: Menu

  /// The Servers menu and the Run pulldown show every failure by its server, so none is unseen after either opens.
  func seeFailures() {
    for server in latest { server.dismiss() }
  }

  /// The menu bar's Servers menu and the toolbar's Run pulldown: the servers and the tasks under their own headers, each checked
  /// while it runs, then the pages of the servers that run, Stop All and the log command.
  func menuItems() -> [NSMenuItem] {
    if offer.problem != nil { return [item(String(localized: .serverProblemMenu), #selector(showLaunchFileProblem(_:)))] }

    let entries = entries.filter { !$0.id.isTask } + entries.filter(\.id.isTask)
    guard !entries.isEmpty else { return [WindowServers.placeholder] }

    var items: [NSMenuItem] = []

    for (index, entry) in entries.enumerated() {
      if index == 0 || entry.id.isTask != entries[index - 1].id.isTask {
        if index > 0 { items.append(.separator()) }

        items.append(.sectionHeader(title: String(localized: entry.id.isTask ? .serverTasks : .sidebarServers)))
      }

      let key = entry.configured && index < 9 ? "\(index + 1)" : ""
      items += serverItems(entry, key: key)
    }

    let pages = entries.compactMap { entry -> NSMenuItem? in
      guard entry.isRunning, let address = entry.address else { return nil }

      return item(String(localized: .serverOpenPage(address: address.replacing(/^[a-z]+:\/\//, with: ""))), #selector(openServerPage(_:)), entry.id)
    }

    if !pages.isEmpty { items += [.separator()] + pages }

    let log = item(String(localized: .serverShowLog), #selector(BottomPanel.showServerLog(_:)))
    log.target = panel
    return items + [.separator(), item(String(localized: .serverStopAll), #selector(stopAllServers(_:))), log]
  }

  /// A job's own menu, wherever its row or pin shows: Start, or Stop and Restart, then a server's Open Page once it answers and Copy
  /// Address once it has one, then Show Log once it has run. Empty for a job the project no longer has.
  func items(for job: PreviewServers.JobID) -> [NSMenuItem] {
    guard let entry = entries.first(where: { $0.id == job }) else { return [] }

    var items = [entry.isRunning ? item(String(localized: .serverStop), #selector(stopServer(_:)), job) : item(String(localized: .serverStart), #selector(startServer(_:)), job)]

    if entry.isRunning { items.append(item(String(localized: .serverRestart), #selector(restartServer(_:)), job)) }

    var page: [NSMenuItem] = []

    if !job.isTask, entry.state == .running { page.append(item(String(localized: .serverOpenPageCommand), #selector(openServerPage(_:)), job)) }

    if !job.isTask, entry.host != nil { page.append(item(String(localized: .serverCopyAddress), #selector(copyServerAddress(_:)), job)) }

    if !page.isEmpty { items += [.separator()] + page }

    guard entry.run != nil else { return items }

    return items + [.separator(), item(String(localized: .serverShowLog), #selector(showJobLog(_:)), job)]
  }

  /// The Run pulldown's menu, whose first item the pull-down takes for its title, so a blank one keeps the first header.
  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = [NSMenuItem()] + menuItems() }

  func menuWillOpen(_ menu: NSMenu) { seeFailures() }

  static var placeholder: NSMenuItem {
    let item = NSMenuItem(title: String(localized: .serverNone), action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  /// A running server is checked and says how long it has run under its name, a failed one how it ended. The Option alternate
  /// restarts a running server.
  private func serverItems(_ entry: Entry, key: String) -> [NSMenuItem] {
    let isRunning = entry.isRunning
    let main = item(entry.name, isRunning ? #selector(stopServer(_:)) : #selector(startServer(_:)), entry.id, key: key)
    main.state = isRunning ? .on : .off
    main.subtitle = entry.run?.menuStatus(now: .now)

    if entry.run?.failed == true {
      main.showImage(NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: .serverFailed))?.withSymbolConfiguration(.init(paletteColors: [.systemRed])))
    }

    guard isRunning else { return [main] }

    let alternate = item(String(localized: .serverRestartNamed(server: entry.name)), #selector(restartServer(_:)), entry.id, key: key)
    alternate.keyEquivalentModifierMask.insert(.option)
    alternate.isAlternate = true
    return [main, alternate]
  }

  private func item(_ title: String, _ action: Selector, _ job: PreviewServers.JobID? = nil, key: String = "") -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : [.control, .command]
    item.target = self
    item.representedObject = job
    return item
  }
}

/// Fills the menu bar's Servers menu from the project window in front, when the menu opens and when a key press may be one of its shortcuts.
@MainActor
public final class ServersMenuDelegate: NSObject, NSMenuDelegate {
  public func menuNeedsUpdate(_ menu: NSMenu) { menu.items = ProjectWindowController.front?.servers.menuItems() ?? [WindowServers.placeholder] }

  public func menuWillOpen(_ menu: NSMenu) { ProjectWindowController.front?.servers.seeFailures() }
}
