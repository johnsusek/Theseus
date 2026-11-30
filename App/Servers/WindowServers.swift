import AppKit
import Observation

/// A project window's dev servers, for the project of the conversation on screen. The Servers menus and the log pane act through it;
/// swapping conversations swaps the project and stops nothing. It fills the toolbar's Servers menu as that menu's delegate.
@MainActor
@Observable
final class WindowServers: NSObject, NSMenuItemValidation, NSMenuDelegate {
  private(set) var project: URL?
  /// The server whose output the log pane shows.
  private(set) var logged: PreviewServers.Server?
  private(set) var showsLog = false
  @ObservationIgnored weak var window: NSWindow?
  @ObservationIgnored private weak var conversation: ConversationController?
  @ObservationIgnored private let runner: PreviewServers

  var offer: PreviewServers.Offer { project.flatMap { runner.offers[$0] } ?? .init() }

  /// The project's latest server of each configuration, in launch.json's order.
  var latest: [PreviewServers.Server] { project.map { project in offer.configurations.compactMap { runner.server(named: $0.name, in: project) } } ?? [] }

  var activity: ServerActivity { ServerActivity(servers: latest) }

  /// The server whose log Show Log opens: the one picked last, else the one that started last.
  private var logTarget: PreviewServers.Server? { logged ?? latest.max { $0.started < $1.started } }

  init(runner: PreviewServers) { self.runner = runner }

  /// Shows the servers of `conversation`'s project, whose browser opens a running server's page.
  func show(_ project: URL, for conversation: ConversationController) {
    self.conversation = conversation
    let key = project.standardizedFileURL
    guard key != self.project else { return }

    self.project = key
    logged = nil
    showsLog = false
    runner.watch(key)
  }

  // MARK: Running

  func start(_ name: String) async {
    guard let project else { return }

    do {
      _ = try await runner.start(name, in: project)
    } catch {
      await report(String(localized: .serverStartFailed(server: name)), error.localizedDescription)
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

  /// Opens a running server's page in the shown conversation's browser, in the tab already on that server or a new one.
  func openPage(_ server: PreviewServers.Server) {
    guard let browser = conversation?.browser else { return }

    let tab = browser.tabs.first { $0.url?.host() == server.url.host() && $0.url?.port == server.url.port } ?? browser.openTab()
    browser.select(tab)
    _ = try? browser.open(server.url.absoluteString, in: tab)
    browser.show()
  }

  // MARK: Log

  /// Shows the server's output in the log pane, which counts as seeing how it ended.
  func showLog(_ server: PreviewServers.Server) {
    logged = server
    showsLog = true
    server.dismiss()
  }

  // MARK: Commands

  private func configuration(_ sender: NSMenuItem) -> String? { sender.representedObject as? String }

  private func server(_ sender: NSMenuItem) -> PreviewServers.Server? {
    guard let project, let name = configuration(sender) else { return nil }

    return runner.server(named: name, in: project)
  }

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

  @objc func toggleServerLog(_ sender: Any?) {
    if showsLog { return showsLog = false }

    if let logTarget { showLog(logTarget) }
  }

  @objc func showLaunchFileProblem(_ sender: Any?) {
    guard let problem = offer.problem else { return }

    Task { await report(String(localized: .serverProblemTitle), problem) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleServerLog(_:)):
      menuItem.title = String(localized: showsLog ? .serverHideLog : .serverShowLog)
      return showsLog || logTarget != nil
    case #selector(stopAllServers(_:)):
      return latest.contains(where: \.isRunning)
    default:
      return true
    }
  }

  // MARK: Menu

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = menuItems(forMenuBar: false) }

  /// An open Servers menu shows every failure under its server, so none is unseen after.
  func menuWillOpen(_ menu: NSMenu) {
    for server in latest { server.dismiss() }
  }

  /// A Servers menu: every configuration, checked while its server runs, the pages of the ones that run, Stop All and the log command.
  /// The menu bar's copy has the shortcuts.
  func menuItems(forMenuBar: Bool) -> [NSMenuItem] {
    if offer.problem != nil { return [item(String(localized: .serverProblemMenu), #selector(showLaunchFileProblem(_:)))] }

    guard let project, !offer.configurations.isEmpty else { return [WindowServers.placeholder] }

    var items: [NSMenuItem] = []

    for (index, configuration) in offer.configurations.enumerated() {
      items += serverItems(configuration.name, runner.server(named: configuration.name, in: project), key: forMenuBar && index < 9 ? "\(index + 1)" : "")
    }

    let running = latest.filter(\.isRunning)

    if !running.isEmpty { items.append(.separator()) }

    for server in running {
      items.append(item(String(localized: .serverOpenPage(address: server.url.absoluteString.replacing(/^[a-z]+:\/\//, with: ""))), #selector(openServerPage(_:)), server.name))
    }

    let log = item(String(localized: .serverShowLog), #selector(toggleServerLog(_:)), key: forMenuBar ? "y" : "")
    log.keyEquivalentModifierMask = forMenuBar ? [.command, .shift] : []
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
final class ServersMenuDelegate: NSObject, NSMenuDelegate {
  /// With a sheet open the key window is its own, and the project window is the main one.
  private var servers: WindowServers? {
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)

    return (front.isEmpty ? NSApp.orderedWindows : front).lazy.compactMap { ($0.windowController as? ProjectWindowController)?.servers }.first
  }

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = servers?.menuItems(forMenuBar: true) ?? [WindowServers.placeholder] }

  func menuWillOpen(_ menu: NSMenu) { servers?.menuWillOpen(menu) }
}
