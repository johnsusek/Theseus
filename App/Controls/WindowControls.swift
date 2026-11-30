import AppKit
import Observation

/// A project window's controls, for the project of the conversation on screen. The Run menu, the Activity popover and the log pane all
/// act through it; swapping conversations swaps the project and stops nothing.
@MainActor
@Observable
final class WindowControls: NSObject, NSMenuItemValidation {
  /// What the Run menu is built from. Output arriving changes `runs` twice a second, so a menu is rebuilt only when this differs.
  struct MenuState: Equatable {
    var problem: String?
    var controls: [Control] = []
    var running: Set<String> = []
    var unapproved: Set<String> = []
    /// The controls with a text param nobody has filled in.
    var lacking: Set<String> = []
    var last: Control?
  }

  private(set) var project: ProjectControls?
  /// The control whose output the log pane shows.
  private(set) var logged: String?
  private(set) var showsLog = false
  /// Counts the runs that ended well and have left the Activity list since, which no model change announces.
  private var lapses = 0
  @ObservationIgnored weak var window: NSWindow?
  @ObservationIgnored private weak var conversation: ConversationController?
  @ObservationIgnored private let values = ControlValues()
  @ObservationIgnored private var popover: NSPopover?
  @ObservationIgnored private var lapse: Task<Void, Never>?

  private var lastKey: String? { project.map { "LastControl \($0.project.path)" } }

  /// The control the user ran last, which Run and the toolbar button run again; the first one before any ran.
  var last: Control? {
    let id = lastKey.flatMap { UserDefaults.standard.string(forKey: $0) }

    return project?.controls.first { $0.id == id } ?? project?.controls.first
  }

  var activity: ControlActivity {
    _ = lapses

    return ControlActivity(controls: project?.controls ?? [], runs: project?.runs ?? [:], now: .now)
  }

  var menuState: MenuState {
    guard let project else { return MenuState() }

    let controls = project.controls

    return MenuState(
      problem: project.problem,
      controls: controls,
      running: Set(project.runs.filter(\.value.isRunning).keys),
      unapproved: Set(controls.filter { !project.isApproved($0, values: values.values(for: $0, in: project.project)) }.map(\.id)),
      lacking: Set(controls.filter { $0.lacksValues(values.values(for: $0, in: project.project)) }.map(\.id)),
      last: last
    )
  }

  /// The control whose log Show Log opens: the one picked last, else one that runs, else the one that ended last.
  private var logTarget: String? {
    if let logged, project?.runs[logged] != nil { return logged }

    return project?.runs.max { ($0.value.ended ?? .distantFuture) < ($1.value.ended ?? .distantFuture) }?.key
  }

  /// The Activity toolbar item, when the popover has it to point at.
  private var activityItem: NSToolbarItem? {
    guard let toolbar = window?.toolbar, toolbar.isVisible else { return nil }

    return toolbar.items.first { $0.itemIdentifier == .controlActivity && !$0.isHidden }
  }

  override init() {
    super.init()
    keepCurrent(self) { $0.followActivity() }
  }

  /// Shows the controls of `controls`' project, for `conversation`, whose browser opens a running server's page.
  func show(_ controls: ProjectControls, for conversation: ConversationController) {
    self.conversation = conversation
    guard controls !== project else { return }

    project = controls
    logged = nil
    showsLog = false
  }

  /// Looks again when the next run that ended well leaves the list, and closes the popover once it has nothing to list.
  private func followActivity() {
    let activity = activity

    lapse?.cancel()

    if activity.entries.isEmpty { popover?.close() }

    guard let next = activity.nextChange else { return }

    lapse = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow) + 0.05))
      guard !Task.isCancelled else { return }

      self?.lapses += 1
    }
  }

  // MARK: Running

  /// Starts `control` with the values picked for it. A text param nobody filled in asks for its value first, and a definition no
  /// permission card showed the user asks for approval.
  func run(_ control: Control, askingOptions: Bool = false) async {
    guard let project else { return }

    let lastKey = lastKey
    var picked = values.values(for: control, in: project.project)

    if askingOptions || control.lacksValues(picked) {
      guard let chosen = await askOptions(control, stored: picked) else { return }

      picked = chosen
    }

    do {
      if !project.isApproved(control, values: picked) {
        let command = try control.rendered(picked)
        let directory = try project.workingDirectory(for: control)
        guard await confirm(control, command: command, directory: directory) else { return }

        project.approve(control, command: command, directory: directory)
      }

      try await project.start(control, values: picked)

      if let lastKey { UserDefaults.standard.set(control.id, forKey: lastKey) }
    } catch {
      await report(String(localized: .controlRunFailed(control: control.title)), error.localizedDescription)
    }
  }

  /// Stops the control and starts it again once its process is gone.
  func restart(_ control: Control) {
    guard let project else { return }

    Task {
      project.stop(control.id)
      _ = await project.wait(for: control.id, limit: .seconds(10))
      guard self.project === project else { return }

      await run(control)
    }
  }

  private func askOptions(_ control: Control, stored: [String: String]) async -> [String: String]? {
    guard let project, let window else { return nil }

    let form = ControlParamsForm(control: control, stored: stored, folder: project.project)
    let alert = NSAlert()
    alert.messageText = control.title
    alert.informativeText = control.help ?? ""
    alert.accessoryView = form
    alert.addButton(withTitle: String(localized: control.kind == .toggle ? .controlStart : .controlRun))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.window.initialFirstResponder = form.firstField
    guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }

    for (name, value) in form.values { values.set(value, for: name, of: control, in: project.project) }

    return values.values(for: control, in: project.project)
  }

  private func confirm(_ control: Control, command: String, directory: URL) async -> Bool {
    guard let window else { return false }

    let shown = NSTextField(wrappingLabelWithString: command)
    shown.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    shown.isSelectable = true
    shown.frame.size = shown.sizeThatFits(NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))

    let alert = NSAlert()
    alert.messageText = String(localized: .controlConfirmTitle(control: control.title))
    alert.informativeText = String(localized: .controlConfirmDirectory(directory: (directory.path as NSString).abbreviatingWithTildeInPath))
    alert.accessoryView = shown
    alert.addButton(withTitle: String(localized: .controlConfirmApprove))
    alert.addButton(withTitle: String(localized: .commonCancel))
    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }

  private func report(_ title: String, _ text: String) async {
    guard let window else { return }

    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    _ = await alert.beginSheetModal(for: window)
  }

  /// Opens a running server's page in the shown conversation's browser, in the tab already on that server or a new one.
  func openPage(_ control: Control) {
    guard let address = control.url, let target = URL(string: address), let browser = conversation?.browser else { return }

    let tab = browser.tabs.first { $0.url?.host() == target.host() && $0.url?.port == target.port } ?? browser.openTab()
    browser.select(tab)
    _ = try? browser.open(address, in: tab)
    browser.show()
  }

  // MARK: Log

  /// Shows the control's output in the log pane, which counts as seeing how its run ended.
  func showLog(_ id: String) {
    logged = id
    showsLog = true
    project?.dismiss(id)
  }

  // MARK: Commands

  private func control(_ sender: NSMenuItem) -> Control? {
    project?.controls.first { $0.id == sender.representedObject as? String }
  }

  /// A control's own menu item: runs it, or stops it while it runs.
  @objc func chooseControl(_ sender: NSMenuItem) {
    guard let project, let control = control(sender) else { return }

    if project.runs[control.id]?.isRunning == true { return project.stop(control.id) }

    Task { await run(control) }
  }

  @objc func chooseControlWithOptions(_ sender: NSMenuItem) {
    guard let control = control(sender) else { return }

    Task { await run(control, askingOptions: true) }
  }

  /// Controls > Run and the toolbar button: the last control again, with its options first on an Option-click. One that still runs
  /// shows where to stop it.
  @objc func runLastControl(_ sender: Any?) {
    guard let project, let control = last else { return }

    if project.runs[control.id]?.isRunning == true { return showActivity(nil) }

    let asksOptions = sender is NSToolbarItem && NSEvent.modifierFlags.contains(.option) && !control.params.isEmpty

    Task { await run(control, askingOptions: asksOptions) }
  }

  @objc func openControlPage(_ sender: NSMenuItem) {
    if let control = control(sender) { openPage(control) }
  }

  @objc func showActivity(_ sender: Any?) {
    guard let item = activityItem, !activity.entries.isEmpty else { return }

    let popover = popover ?? NSPopover()
    popover.behavior = .transient
    popover.contentViewController = popover.contentViewController ?? ActivityViewController(controls: self)
    self.popover = popover
    popover.show(relativeTo: item)
  }

  func closeActivity() { popover?.close() }

  @objc func toggleControlLog(_ sender: Any?) {
    if showsLog { return showsLog = false }

    if let logTarget { showLog(logTarget) }
  }

  @objc func showControlsProblem(_ sender: Any?) {
    guard let problem = project?.problem else { return }

    Task { await report(String(localized: .controlProblemTitle), problem) }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(showActivity(_:)):
      return activityItem != nil && !activity.entries.isEmpty
    case #selector(toggleControlLog(_:)):
      menuItem.title = String(localized: showsLog ? .controlHideLog : .controlShowLog)
      return showsLog || logTarget != nil
    default:
      return true
    }
  }

  // MARK: Menu

  /// The Run menu: every control, the pages of the servers that run, and the Activity and log commands. The menu bar's copy also has
  /// Run for the last control, and the shortcuts.
  func menuItems(_ state: MenuState, forMenuBar: Bool) -> [NSMenuItem] {
    if state.problem != nil { return [item(String(localized: .controlProblemMenu), #selector(showControlsProblem(_:)))] }

    guard !state.controls.isEmpty else { return [WindowControls.placeholder] }

    var items: [NSMenuItem] = []
    var index = 0

    if forMenuBar, let last = state.last { items += [item(String(localized: .controlRunNamed(control: last.title)), #selector(runLastControl(_:)), key: "r"), .separator()] }

    for section in ControlSection.sections(state.controls) {
      if let title = section.title { items.append(.sectionHeader(title: title)) }

      for control in section.controls {
        items += controlItems(control, state, key: forMenuBar && index < 9 ? "\(index + 1)" : "")
        index += 1
      }
    }

    let pages = state.controls.filter { state.running.contains($0.id) && $0.url != nil }

    if !pages.isEmpty { items.append(.separator()) }

    for control in pages { items.append(item(String(localized: .controlOpenPage(address: control.address ?? "")), #selector(openControlPage(_:)), control.id)) }

    let log = item(String(localized: .controlShowLog), #selector(toggleControlLog(_:)), key: forMenuBar ? "y" : "")
    log.keyEquivalentModifierMask = forMenuBar ? [.command, .shift] : []
    return items + [.separator(), item(String(localized: .controlShowActivity), #selector(showActivity(_:))), log]
  }

  static var placeholder: NSMenuItem {
    let item = NSMenuItem(title: String(localized: .controlNone), action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  /// A running toggle is checked and a running button reads Stop. A control that asks something first ends in an ellipsis, and one
  /// with params has an Option alternate that asks for them.
  private func controlItems(_ control: Control, _ state: MenuState, key: String) -> [NSMenuItem] {
    let isRunning = state.running.contains(control.id)
    let lacksValues = state.lacking.contains(control.id)
    let isUnapproved = state.unapproved.contains(control.id)
    var title = control.title

    if isRunning, control.kind == .button { title = String(localized: .controlStopNamed(control: control.title)) } else if !isRunning, lacksValues || isUnapproved { title += "…" }

    let main = item(title, #selector(chooseControl(_:)), control.id, key: key)
    main.state = isRunning && control.kind == .toggle ? .on : .off
    main.image = NSImage(systemSymbolName: control.symbol ?? (control.kind == .toggle ? "power" : "play"), accessibilityDescription: nil)
    main.toolTip = control.help

    if isUnapproved { main.badge = NSMenuItemBadge(string: String(localized: .controlNeedsReview)) }

    guard !control.params.isEmpty, !isRunning, !lacksValues else { return [main] }

    let options = item(String(localized: .controlWithOptions(control: control.title)), #selector(chooseControlWithOptions(_:)), control.id, key: key)
    options.keyEquivalentModifierMask.insert(.option)
    options.isAlternate = true
    options.image = main.image
    return [main, options]
  }

  private func item(_ title: String, _ action: Selector, _ id: String? = nil, key: String = "") -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : [.control, .command]
    item.target = self
    item.representedObject = id
    return item
  }
}

/// Fills the menu bar's Controls menu from the project window in front, when the menu opens and when a key press may be one of its shortcuts.
final class ControlsMenuDelegate: NSObject, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    // With a popover or a sheet open the key window is theirs, and the project window is the main one.
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)
    let controls = (front.isEmpty ? NSApp.orderedWindows : front).lazy.compactMap { ($0.windowController as? ProjectWindowController)?.controls }.first

    menu.items = controls.map { $0.menuItems($0.menuState, forMenuBar: true) } ?? [WindowControls.placeholder]
  }
}
