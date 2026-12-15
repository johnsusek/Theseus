import AppKit
import ClaudeWorkspace
import TheseusCore

/// Doctor's checklist as an outline: a group per area, a row per check with its status, and under a failing check a row per item.
/// Return or a double-click on an item selects it in its own section.
@MainActor
final class OrganizerDoctor: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
  let scroll = NSScrollView()
  private let outline = OrganizerOutline()
  private var groups: [Node] = []
  /// Runs when the selected row changes.
  var onSelect: () -> Void = {}
  /// Runs for Return or a double-click on an item with a row to go to.
  var onJump: (UserScope.Item) -> Void = { _ in }

  final class Node {
    enum Content { case group(UserScope.Check.Group), check(UserScope.Check), item(UserScope.Item) }

    let content: Content
    let children: [Node]

    init(_ content: Content, children: [Node] = []) {
      self.content = content
      self.children = children
    }

    /// Stable across reloads, so the selection and expansion survive them.
    var key: String {
      switch content {
      case .group(let group): group.rawValue
      case .check(let check): check.id.rawValue
      case .item(let item): "\(item.kind?.rawValue ?? "")#\(item.row ?? item.name)#\(item.name)"
      }
    }
  }

  var selectedItem: UserScope.Item? {
    guard let node = outline.item(atRow: outline.selectedRow) as? Node, case .item(let item) = node.content else { return nil }

    return item
  }

  override init() {
    super.init()

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("check"))

    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .inset
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.doubleAction = #selector(jump)
    outline.setAccessibilityLabel(String(localized: .organizerSectionDoctor))
    scroll.documentView = outline
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
  }

  func show(_ checks: [UserScope.Check]) {
    let selected = (outline.item(atRow: outline.selectedRow) as? Node)?.key

    groups = UserScope.Check.Group.allCases.map { group in
      Node(.group(group), children: checks.filter { $0.id.group == group }.map { check in Node(.check(check), children: check.items.map { Node(.item($0)) }) })
    }
    outline.reloadData()

    for group in groups {
      outline.expandItem(group)

      for check in group.children where !check.children.isEmpty {
        if case .check(let value) = check.content, value.status == .failed || value.status == .warning { outline.expandItem(check) }
      }
    }

    let row = selected.flatMap { key in (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? Node)?.key == key } }
    outline.selectRowIndexes(row.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }

  @objc private func jump() {
    guard let item = selectedItem, item.kind != nil, item.row != nil else { return }

    onJump(item)
  }

  // MARK: Data source

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? groups.count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[index] ?? groups[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !((item as? Node)?.children.isEmpty ?? true) }

  // MARK: Delegate

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
    guard let node = item as? Node, case .group = node.content else { return false }

    return true
  }

  /// Groups stay open.
  func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { !self.outlineView(outlineView, isGroupItem: item) }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { !self.outlineView(outlineView, isGroupItem: item) }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let node = item as? Node else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("doctor")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? OrganizerDoctorCell ?? OrganizerDoctorCell()

    cell.identifier = identifier

    switch node.content {
    case .group(let group):
      cell.show(symbol: nil, title: Self.title(of: group), trailing: "")
    case .check(let check):
      // A check that fails with nothing to list, such as Signed In, shows no count.
      let count = check.items.isEmpty || check.status == .passed || check.status == .running ? "" : check.items.count.formatted()
      cell.show(symbol: Self.symbol(of: check.status), title: Self.title(of: check.id), trailing: check.reason.map(Self.text) ?? count)
    case .item(let item):
      cell.show(symbol: nil, title: item.name, trailing: item.reason.map(Self.text) ?? "")
    }

    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) { onSelect() }

  // MARK: Text

  private static func symbol(of status: UserScope.Check.Status) -> (String, NSColor) {
    switch status {
    case .running: ("circle.dotted", .secondaryLabelColor)
    case .passed: ("checkmark.circle.fill", .systemGreen)
    case .warning: ("exclamationmark.triangle.fill", .systemYellow)
    case .failed: ("xmark.circle.fill", .systemRed)
    }
  }

  static func text(of reason: UserScope.Reason) -> String {
    switch reason {
    case .text(let text): text
    case .source(let source): OrganizerSection.title(of: source)
    case .date(let date): updatedText(date, now: .now)
    case .newest(let version): String(localized: .organizerReasonNewest(version: version))
    case .same: String(localized: .organizerReasonSame)
    case .differs: String(localized: .organizerReasonDiffers)
    case .offline: String(localized: .organizerReasonOffline)
    case .notUsed: String(localized: .organizerReasonNotUsed)
    case .noSkillFile: String(localized: .organizerReasonNoSkillFile)
    case .noDescription: String(localized: .organizerReasonNoDescription)
    case .notInstalled: String(localized: .organizerReasonNotInstalled)
    case .missing: String(localized: .organizerReasonMissing)
    case .unreadable: String(localized: .organizerReasonUnreadable)
    }
  }

  private static func title(of group: UserScope.Check.Group) -> String {
    switch group {
    case .installation: String(localized: .organizerGroupInstallation)
    case .skills: String(localized: .organizerSectionSkills)
    case .plugins: String(localized: .organizerSectionPlugins)
    case .servers: String(localized: .organizerSectionServers)
    }
  }

  private static func title(of check: UserScope.Check.ID) -> String {
    switch check {
    case .claudeStarts: String(localized: .organizerCheckClaudeStarts)
    case .signedIn: String(localized: .organizerCheckSignedIn)
    case .installationCheck: String(localized: .organizerCheckInstallation)
    case .cliUpToDate, .skillsUpToDate, .pluginsUpToDate: String(localized: .organizerCheckUpToDate)
    case .settingsFiles: String(localized: .organizerCheckSettingsFiles)
    case .skillsComplete: String(localized: .organizerCheckComplete)
    case .skillLinks: String(localized: .organizerCheckLinks)
    case .uniqueNames: String(localized: .organizerCheckUniqueNames)
    case .uniqueContent: String(localized: .organizerCheckUniqueContent)
    case .copies: String(localized: .organizerCheckCopies)
    case .inUse: String(localized: .organizerCheckInUse)
    case .pluginsInstalled: String(localized: .organizerCheckInstalled)
    case .synced: String(localized: .organizerCheckSynced)
    case .serverCommands: String(localized: .organizerCheckCommands)
    case .connected: String(localized: .organizerConnected)
    case .authenticated: String(localized: .organizerCheckAuthenticated)
    }
  }
}

/// Return does what a double-click does.
private final class OrganizerOutline: NSOutlineView {
  override func keyDown(with event: NSEvent) {
    guard event.charactersIgnoringModifiers == "\r", let doubleAction else { return super.keyDown(with: event) }

    NSApp.sendAction(doubleAction, to: target, from: self)
  }
}

/// A Doctor row: a status symbol for a check, its title, and a count or reason at the trailing edge.
private final class OrganizerDoctorCell: NSTableCellView {
  private let symbol = NSImageView()
  private let trailing = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)

    let title = NSTextField(labelWithString: "")
    let stack = NSStackView(views: [symbol, title, trailing])

    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    trailing.textColor = .secondaryLabelColor
    trailing.lineBreakMode = .byTruncatingMiddle
    trailing.alignment = .right
    trailing.allowsExpansionToolTips = true
    trailing.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    trailing.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    textField = title
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("OrganizerDoctorCell is built in code") }

  func show(symbol name: (String, NSColor)?, title: String, trailing text: String) {
    symbol.image = name.flatMap { NSImage(systemSymbolName: $0.0, accessibilityDescription: nil) }
    symbol.contentTintColor = name?.1
    symbol.isHidden = name == nil
    textField?.stringValue = title
    trailing.stringValue = text
  }
}
