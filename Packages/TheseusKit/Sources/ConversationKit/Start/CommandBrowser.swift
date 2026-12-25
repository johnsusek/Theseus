import AppKit
import TheseusCore

/// Browse…'s popover: every command the user can run under its group, narrowed by the search field, each with a checkbox that puts it on
/// the start screen's Commands panel or takes it off.
final class CommandBrowser: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private enum Row {
    case group(String)
    case command(Skill)
  }

  var commands: [Skill] = [] {
    didSet { if commands != oldValue, isViewLoaded { reload() } }
  }

  private let isAdded: (Skill) -> Bool
  private let toggle: (Skill) -> Void
  private let search = NSSearchField()
  private let table = NSTableView()
  private var rows: [Row] = []

  init(isAdded: @escaping (Skill) -> Bool, toggle: @escaping (Skill) -> Void) {
    self.isAdded = isAdded
    self.toggle = toggle
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CommandBrowser is built in code") }

  override func loadView() {
    search.placeholderString = String(localized: .commandsSearch)
    search.sendsSearchStringImmediately = true
    search.target = self
    search.action = #selector(filter(_:))

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.usesAutomaticRowHeights = true
    table.selectionHighlightStyle = .none
    table.setAccessibilityLabel(String(localized: .commandsBrowseLabel))
    table.dataSource = self
    table.delegate = self

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false

    let stack = NSStackView(views: [search, scroll])
    stack.orientation = .vertical
    stack.alignment = .width
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    NSLayoutConstraint.activate([stack.widthAnchor.constraint(equalToConstant: 400), scroll.heightAnchor.constraint(equalToConstant: 380)])
    view = stack
    reload()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(search)
  }

  /// Lists the commands the search text matches, each group under its title, with each checkbox showing whether its command is added.
  func reload() {
    // The checkboxes read `/name`, so a typed slash still matches.
    let query = String(search.stringValue.drop { $0 == "/" })
    let matched = query.isEmpty ? commands : commands.filter { $0.name.localizedStandardContains(query) || $0.description.localizedStandardContains(query) }
    rows = Set(matched.map(\.group)).sorted().flatMap { group in [Row.group(group.title)] + matched.filter { $0.group == group }.map(Row.command) }
    table.reloadData()
  }

  @objc private func filter(_ sender: Any?) { reload() }

  @objc private func toggled(_ sender: NSButton) {
    guard rows.indices.contains(sender.tag), case .command(let skill) = rows[sender.tag] else { return }

    toggle(skill)
    sender.state = isAdded(skill) ? .on : .off
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
    guard case .group = rows[row] else { return false }

    return true
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    switch rows[row] {
    case .group(let title):
      let label = NSTextField(labelWithString: title)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
      label.textColor = .secondaryLabelColor
      return label
    case .command(let skill):
      let checkbox = NSButton(checkboxWithTitle: "/\(skill.name)", target: self, action: #selector(toggled(_:)))
      checkbox.tag = row
      checkbox.state = isAdded(skill) ? .on : .off
      checkbox.setContentHuggingPriority(.required, for: .horizontal)
      checkbox.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

      // Line breaks read as spaces, as on the Commands panel.
      let description = NSTextField(labelWithString: skill.description.split(whereSeparator: \.isNewline).joined(separator: " "))
      description.textColor = .secondaryLabelColor
      description.lineBreakMode = .byTruncatingTail
      description.usesSingleLineMode = true
      description.toolTip = skill.description.isEmpty ? nil : skill.description
      description.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      let line = NSStackView(views: [checkbox, description])
      line.orientation = .horizontal
      line.spacing = 6
      line.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
      return line
    }
  }
}
