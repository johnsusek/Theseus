import AppKit
import Observation
import TheseusCore

/// A project window's dev servers and tasks, for the project of the conversation on screen. The Servers menu, the toolbar's servers popover and
/// the bottom panel act through it; swapping conversations swaps the project and stops nothing.
@MainActor
@Observable
final class WindowServers: NSObject, NSMenuItemValidation {
  private(set) var project: URL?
  @ObservationIgnored weak var window: NSWindow?
  /// Where Show Log opens a server's output.
  @ObservationIgnored weak var panel: BottomPanel?
  @ObservationIgnored private weak var conversation: ConversationController?
  @ObservationIgnored private let runner: PreviewServers

  var offer: PreviewServers.Offer { project.flatMap { runner.offers[$0] } ?? .init() }

  /// The project's latest server of each configuration, in launch.json's order, then of each task, then running servers whose configuration was renamed or removed.
  var latest: [PreviewServers.Server] {
    guard let project else { return [] }

    let names = (offer.configurations + offer.tasks).map(\.name)
    let orphans = runner.servers.filter { $0.project == project && $0.isRunning && !names.contains($0.name) }
    return names.compactMap { runner.server(named: $0, in: project) } + orphans
  }

  var activity: ServerActivity { ServerActivity(servers: latest) }

  init(runner: PreviewServers) { self.runner = runner }

  /// Shows the servers of `conversation`'s project, whose Viewer opens a running server's page.
  func show(_ project: URL, for conversation: ConversationController) {
    self.conversation = conversation
    let key = project.standardizedFileURL
    guard key != self.project else { return }

    self.project = key
    runner.watch(key)
  }

  /// The project's latest server of the configuration `name`.
  func server(named name: String) -> PreviewServers.Server? { project.flatMap { runner.server(named: name, in: $0) } }

  // MARK: Running

  /// Stops the server, or starts it once it is not running.
  func toggle(_ name: String) {
    if let server = server(named: name), server.isRunning { return runner.stop(server) }

    Task { await start(name) }
  }

  /// A server that starts opens its page in the Viewer and a task its log in the bottom panel, if its project still shows. A start that
  /// fails opens the bottom panel on the log. Only a file that changed under the click fails before there is a log, and that one is reported in a sheet.
  func start(_ name: String) async {
    guard let project else { return }

    // One still starting is this start's too: the runner joins it.
    let previous = runner.server(named: name, in: project).flatMap { $0.isRunning ? nil : $0 }
    let isTask = offer.tasks.contains { $0.name == name }

    do {
      let server = try await isTask ? runner.runTask(name, in: project) : runner.start(name, in: project)
      guard self.project == project else { return }

      if isTask { panel?.showLog(name) } else { openPage(server) }
    } catch {
      guard let server = runner.server(named: name, in: project), server !== previous else {
        return await report(String(localized: .serverStartFailed(server: name)), error.localizedDescription)
      }

      if server.startFailure != nil, self.project == project { panel?.showLog(name) }
    }
  }

  /// Stops the server and starts it again once its process is gone.
  func restart(_ server: PreviewServers.Server) async {
    runner.stop(server)
    await runner.wait(for: server, limit: .seconds(10))
    guard project == server.project else { return }

    await start(server.name)
  }

  private func report(_ title: String, _ text: String) async {
    guard let window else { return }

    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    _ = await alert.beginSheetModal(for: window)
  }

  /// Opens a running server's page in the shown conversation's Viewer, where that server already shows or as a new page.
  func openPage(_ server: PreviewServers.Server) { conversation?.showInViewer(.page(server.url.absoluteString)) }

  // MARK: Commands

  private func configuration(_ sender: NSMenuItem) -> String? { sender.representedObject as? String }

  private func server(_ sender: NSMenuItem) -> PreviewServers.Server? { configuration(sender).flatMap { server(named: $0) } }

  /// An idle server's menu item. A menu left open can be stale, so one that runs by now stays as it is.
  @objc func startServer(_ sender: NSMenuItem) {
    guard let name = configuration(sender), server(sender)?.isRunning != true else { return }

    Task { await start(name) }
  }

  @objc func stopServer(_ sender: NSMenuItem) {
    if let server = server(sender) { runner.stop(server) }
  }

  @objc func restartServer(_ sender: NSMenuItem) {
    guard let server = server(sender) else { return }

    Task { await restart(server) }
  }

  @objc func openServerPage(_ sender: NSMenuItem) {
    if let server = server(sender) { openPage(server) }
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

  /// The Servers menu and the servers popover show every failure by its server, so none is unseen after either opens.
  func seeFailures() {
    for server in latest { server.dismiss() }
  }

  /// The menu bar's Servers menu: every configuration, checked while its server runs, then the tasks, the pages of the servers that
  /// run, Stop All and the log command.
  func menuItems() -> [NSMenuItem] {
    if offer.problem != nil { return [item(String(localized: .serverProblemMenu), #selector(showLaunchFileProblem(_:)))] }

    let configured = offer.configurations + offer.tasks

    guard let project, !latest.isEmpty || !configured.isEmpty else { return [WindowServers.placeholder] }

    var items: [NSMenuItem] = []

    for (index, configuration) in configured.enumerated() {
      if configuration.isTask, index == offer.configurations.count {
        if index > 0 { items.append(.separator()) }

        items.append(.sectionHeader(title: String(localized: .serverTasks)))
      }

      items += serverItems(configuration.name, runner.server(named: configuration.name, in: project), key: index < 9 ? "\(index + 1)" : "")
    }

    // Servers still running after their configuration was renamed or removed, so they can be stopped.
    for server in latest where !configured.contains(where: { $0.name == server.name }) { items += serverItems(server.name, server, key: "") }

    let running = latest.filter { $0.isRunning && !$0.isTask }

    if !running.isEmpty { items.append(.separator()) }

    for server in running {
      items.append(item(String(localized: .serverOpenPage(address: server.url.absoluteString.replacing(/^[a-z]+:\/\//, with: ""))), #selector(openServerPage(_:)), server.name))
    }

    let log = item(String(localized: .serverShowLog), #selector(BottomPanel.showServerLog(_:)))
    log.target = panel
    return items + [.separator(), item(String(localized: .serverStopAll), #selector(stopAllServers(_:))), log]
  }

  static var placeholder: NSMenuItem {
    let item = NSMenuItem(title: String(localized: .serverNone), action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  /// A running server is checked and says how long it has run under its name, a failed one how it ended. The Option alternate
  /// restarts a running server.
  private func serverItems(_ name: String, _ server: PreviewServers.Server?, key: String) -> [NSMenuItem] {
    let isRunning = server?.isRunning == true
    let main = item(name, isRunning ? #selector(stopServer(_:)) : #selector(startServer(_:)), name, key: key)
    main.state = isRunning ? .on : .off
    main.subtitle = server?.menuStatus(now: .now)

    if server?.failed == true {
      main.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: .serverFailed))?.withSymbolConfiguration(.init(paletteColors: [.systemRed]))

      // macOS 27 hides menu item images unless asked to show them.
      if #available(macOS 27, *) { main.preferredImageVisibility = .visible }
    }

    guard isRunning else { return [main] }

    let alternate = item(String(localized: .serverRestartNamed(server: name)), #selector(restartServer(_:)), name, key: key)
    alternate.keyEquivalentModifierMask.insert(.option)
    alternate.isAlternate = true
    return [main, alternate]
  }

  private func item(_ title: String, _ action: Selector, _ name: String? = nil, key: String = "") -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : [.control, .command]
    item.target = self
    item.representedObject = name
    return item
  }
}

/// Fills the menu bar's Servers menu from the project window in front, when the menu opens and when a key press may be one of its shortcuts.
@MainActor
final class ServersMenuDelegate: NSObject, NSMenuDelegate {
  /// With a sheet open the key window is its own, and the project window is the main one.
  private var servers: WindowServers? {
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)

    return (front.isEmpty ? NSApp.orderedWindows : front).lazy.compactMap { ($0.windowController as? ProjectWindowController)?.servers }.first
  }

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = servers?.menuItems() ?? [WindowServers.placeholder] }

  func menuWillOpen(_ menu: NSMenu) { servers?.seeFailures() }
}
