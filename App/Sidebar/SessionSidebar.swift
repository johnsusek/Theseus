import AppKit
import ClaudeWorkspace
import QuartzCore

/// A sidebar section's header row. One object per title, so the outline view sees the same item across reloads.
private final class SidebarHeader {
  let title: String

  init(_ title: String) { self.title = title }
}

/// A conversation window's sidebar, with subsessions under their parent. A plain click or Return opens a single selection.
final class SessionSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  var onOpen: (Session) -> Void = { _ in }
  /// The list lost keyboard focus, so rows it held in place may move.
  var onBlur: () -> Void = {}
  var onTrigger: (TriggerItem) -> Void = { _ in }
  var onRun: (TriggerRun) -> Void = { _ in }
  weak var commandTarget: AnyObject?
  /// The session of the conversation beside the sidebar, which the selection returns to.
  weak var current: Session? {
    // The conversation re-sets this on every refresh; re-selecting each time would scroll the list back while someone browses it.
    didSet { if current !== oldValue, !outline.isFocused { selectCurrent() } }
  }
  private let outline = SidebarOutlineView()
  private var style = SidebarStyle()
  /// The outline's effective row size style when the rows were last built.
  private var rowSize = NSTableView.RowSizeStyle.default
  private var roots: [Session] = []
  /// Text from the filter field; only sessions whose title or last prompt contains it list.
  var query = "" {
    didSet { if query != oldValue { show(roots, style: style) } }
  }
  private var rows: [AnyObject] = []
  private var subsessions: [ObjectIdentifier: [Session]] = [:]
  private var headers: [String: SidebarHeader] = [:]
  private var triggers: [TriggerItem] = []
  private var agentOn = true
  private var triggerRows: [String: TriggerRow] = [:]
  private var runRows: [UUID: TriggerRunRow] = [:]
  /// Triggers whose runs the user opened; the rest stay closed.
  private var expandedTriggers: Set<String> = []
  /// Parents the user closed; every other parent opens when the rows are rebuilt.
  private var collapsed: Set<String> = []
  private var isReloading = false
  /// Set before the view loads for a popover whose rows act like a menu's items.
  var isMenu = false
  private var pointer: PointerSelection?

  /// The listed sessions in sidebar order, each followed by its subsessions, collapsed or not.
  var listedSessions: [Session] {
    func flatten(_ sessions: [Session]) -> [Session] { sessions.flatMap { [$0] + flatten(subsessions[ObjectIdentifier($0)] ?? []) } }

    return flatten(rows.compactMap { $0 as? Session })
  }

  private var selectedSessions: [Session] { outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Session } }

  var commandSelection: [Session]? {
    let selected = selectedSessions
    return outline.isFocused || selected.count > 1 ? selected : nil
  }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    // Its effective style follows the sidebar size in System Settings; the delegate sets each row's height.
    outline.rowSizeStyle = .default
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.allowsEmptySelection = true
    outline.allowsMultipleSelection = true
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.onReturn = { [unowned self] in openSelection() }
    outline.onResign = { [unowned self] in
      guard !outline.isFocused else { return }

      onBlur()
      if outline.numberOfSelectedRows <= 1 { selectCurrent() }
    }
    outline.setAccessibilityLabel(String(localized: .sidebarSessions))
    outline.menu = NSMenu()
    outline.menu?.delegate = self

    if isMenu {
      pointer = PointerSelection(outline) { [unowned self] row in
        if outline.item(atRow: row) is Session { outline.selectRowIndexes([row], byExtendingSelection: false) }
      }
    }

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
  }

  /// Lists `triggers` with their runs, then `roots` and their subsessions in `style`. The rows are rebuilt only when the list or the
  /// style changes; otherwise the visible cells refresh in place. While the list has focus its selection stays where the arrows put it.
  func show(_ roots: [Session], style: SidebarStyle, triggers: [TriggerItem] = [], agentOn: Bool = true) {
    var rows: [AnyObject] = []
    self.roots = roots
    let layout = sidebarLayout(roots, style: style, query: query, now: .now)
    let subsessions = layout.children

    if !triggers.isEmpty {
      let title = String(localized: .sidebarSectionTriggers)
      let header = headers[title] ?? SidebarHeader(title)
      headers[title] = header
      rows.append(header)

      for item in triggers {
        let row = triggerRows[item.path] ?? TriggerRow(item)
        row.item = item
        triggerRows[item.path] = row
        rows.append(row)
      }
    }

    for section in layout.sections {
      if let title = section.title {
        let header = headers[title] ?? SidebarHeader(title)
        headers[title] = header
        rows.append(header)
      }

      rows += section.sessions as [AnyObject]
    }

    let size = outline.effectiveRowSizeStyle
    let unchanged = style == self.style && size == rowSize && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && subsessions.mapValues { $0.map(ObjectIdentifier.init) } == self.subsessions.mapValues { $0.map(ObjectIdentifier.init) }
      && triggers == self.triggers && agentOn == self.agentOn

    guard !unchanged else {
      for row in 0..<outline.numberOfRows {
        guard let session = outline.item(atRow: row) as? Session else { continue }

        (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell)?.show(session, style: style, size: size)
      }

      return
    }

    let selected = Set(selectedSessions.map(\.id))
    self.rows = rows
    self.subsessions = subsessions
    self.triggers = triggers
    self.agentOn = agentOn
    self.style = style
    rowSize = size
    outline.titleLine = (SidebarCell.top(style, size), SidebarCell.lineHeight(style, size))
    isReloading = true
    outline.reloadData()
    expand(rows.compactMap { $0 as? Session })

    for row in rows.compactMap({ $0 as? TriggerRow }) where expandedTriggers.contains(row.item.path) { outline.expandItem(row) }

    isReloading = false

    guard !selected.isEmpty else { return selectCurrent() }

    let visibleSelection = IndexSet((0..<outline.numberOfRows).filter { row in
      (outline.item(atRow: row) as? Session).map { selected.contains($0.id) } ?? false
    })

    guard !visibleSelection.isEmpty else { return selectCurrent() }

    outline.selectRowIndexes(visibleSelection, byExtendingSelection: false)
  }

  /// Opens every parent among `sessions` and below them, except the ones the user closed.
  private func expand(_ sessions: [Session]) {
    for session in sessions {
      guard let shown = subsessions[ObjectIdentifier(session)], !collapsed.contains(session.id) else { continue }

      outline.expandItem(session)
      expand(shown)
    }
  }

  func selectCurrent() {
    guard isViewLoaded else { return }

    guard let current else { return outline.deselectAll(nil) }

    var ancestors: [Session] = []
    var ancestor = current.parent

    while let parent = ancestor {
      ancestors.insert(parent, at: 0)
      ancestor = parent.parent
    }

    for parent in ancestors { outline.expandItem(parent) }

    let row = outline.row(forItem: current)

    guard row >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  @objc private func clickRow(_ sender: Any?) {
    let modifiers = NSApp.currentEvent?.modifierFlags ?? []
    let row = outline.clickedRow

    if row >= 0, let trigger = outline.item(atRow: row) as? TriggerRow { return onTrigger(trigger.item) }

    if row >= 0, let run = outline.item(atRow: row) as? TriggerRunRow { return onRun(run.run) }

    guard modifiers.isDisjoint(with: [.command, .shift, .control]), row >= 0, outline.isRowSelected(row) else { return }

    openSelection()
  }

  /// Moves the selection to the session row `step` rows away, for arrows typed in a filter field.
  func moveSelection(by step: Int) {
    let rows = (0..<outline.numberOfRows).filter { outline.item(atRow: $0) is Session }

    guard let first = rows.first, let last = rows.last else { return }

    let index = rows.firstIndex(of: outline.selectedRow).map { $0 + step }
    let row = index.map { rows[min(max($0, 0), rows.count - 1)] } ?? (step > 0 ? first : last)
    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  /// The height of every row, for a popover that fits them.
  var rowsHeight: Double { outline.numberOfRows == 0 ? 0 : outline.rect(ofRow: outline.numberOfRows - 1).maxY }

  func openSelection() {
    guard outline.numberOfSelectedRows == 1, let session = selectedSessions.first else { return }

    onOpen(session)

    // A session open in another window comes forward there; this list goes back to its own session.
    if session !== current { selectCurrent() }
  }

  /// Take a snapshot for the menu because sidebar updates can move rows while it is open.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = outline.clickedRow

    if row >= 0, let trigger = outline.item(atRow: row) as? TriggerRow { return addTriggerItems(to: menu, trigger.item) }

    guard row >= 0, let session = outline.item(atRow: row) as? Session else { return }

    let selected = outline.isRowSelected(row) ? selectedSessions : [session]
    let openItem = menu.addItem(withTitle: String(localized: .menuSessionOpenInNewWindow), action: #selector(ProjectWindowController.openInNewWindow(_:)), keyEquivalent: "")
    openItem.target = commandTarget
    openItem.representedObject = selected
    menu.addItem(.separator())

    for (title, action) in [
      (String(localized: .menuSessionMarkAsRead), #selector(ProjectWindowController.markSessionsRead(_:))),
      (String(localized: .menuSessionPin), #selector(ProjectWindowController.togglePinned(_:))),
      (String(localized: .menuSessionRename), #selector(ProjectWindowController.renameSession(_:))),
      (String(localized: .menuSessionArchive), #selector(ProjectWindowController.toggleArchived(_:)))
    ] {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = commandTarget
      item.representedObject = selected
    }

    guard selected.contains(where: { $0.agent != nil }) else { return }

    menu.addItem(.separator())
    let stop = menu.addItem(withTitle: String(localized: .agentsStop), action: #selector(ProjectWindowController.stopAgents(_:)), keyEquivalent: "")
    stop.target = commandTarget
    stop.representedObject = selected
  }

  /// Arm or Disarm, Pause, Run Now and Show File for a trigger, and the switch that pauses every trigger.
  private func addTriggerItems(to menu: NSMenu, _ item: TriggerItem) {
    let isArmed = item.state == .armed || item.state == .paused
    var entries: [(LocalizedStringResource, Selector)] = [(isArmed ? .triggerMenuDisarm : .triggerMenuArm, isArmed ? #selector(ProjectWindowController.disarmTrigger(_:)) : #selector(ProjectWindowController.armTrigger(_:)))]

    if item.state.canRun {
      entries.append((item.state == .paused ? .triggerMenuResume : .triggerMenuPause, #selector(ProjectWindowController.toggleTriggerPaused(_:))))
      entries.append((.triggerMenuRunNow, #selector(ProjectWindowController.runTriggerNow(_:))))
    }

    entries.append((.triggerMenuShowFile, #selector(ProjectWindowController.showTriggerFile(_:))))

    for (title, action) in entries {
      let menuItem = menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: "")
      menuItem.target = commandTarget
      menuItem.representedObject = item.path
    }

    menu.addItem(.separator())
    menu.addItem(withTitle: String(localized: .menuSessionPauseAllTriggers), action: #selector(AppDelegate.togglePauseAllTriggers(_:)), keyEquivalent: "")
  }

  /// A trigger's latest runs, newest first.
  private func runChildren(_ row: TriggerRow) -> [TriggerRunRow] {
    row.item.runs.prefix(20).map { run in
      let child = runRows[run.id] ?? TriggerRunRow(run)
      child.run = run
      runRows[run.id] = child
      return child
    }
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    if let trigger = item as? TriggerRow { return runChildren(trigger).count }

    guard let session = item as? Session else { return item == nil ? rows.count : 0 }

    return subsessions[ObjectIdentifier(session)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    if let trigger = item as? TriggerRow { return runChildren(trigger)[index] }

    guard let session = item as? Session else { return rows[index] }

    return subsessions[ObjectIdentifier(session), default: []][index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    if let trigger = item as? TriggerRow { return !trigger.item.runs.isEmpty }

    return (item as? Session).map { subsessions[ObjectIdentifier($0)] != nil } ?? false
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is Session })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if item is SidebarHeader { return 26 }

    if item is TriggerRow { return sidebarMetrics(rowSize).rowHeight + 12 }

    if item is TriggerRunRow { return sidebarMetrics(rowSize).rowHeight }

    return SidebarCell.height(style, rowSize)
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    if let trigger = item as? TriggerRow {
      let cell = outlineView.makeView(withIdentifier: TriggerCell.identifier, owner: nil) as? TriggerCell ?? TriggerCell()
      cell.show(trigger.item, agentOn: agentOn)
      return cell
    }

    if let run = item as? TriggerRunRow {
      let cell = outlineView.makeView(withIdentifier: TriggerRunCell.identifier, owner: nil) as? TriggerRunCell ?? TriggerRunCell()
      cell.show(run.run)
      return cell
    }

    guard let session = item as? Session else { return nil }

    let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    cell.show(session, style: style, size: rowSize)
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { item is Session ? SidebarRowView(separators: style.responseLines > 0, isMenu: isMenu) : nil }

  func outlineViewItemDidExpand(_ notification: Notification) {
    if !isReloading, let trigger = notification.userInfo?["NSObject"] as? TriggerRow { expandedTriggers.insert(trigger.item.path) }

    guard !isReloading, let session = notification.userInfo?["NSObject"] as? Session else { return }

    collapsed.remove(session.id)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    if !isReloading, let trigger = notification.userInfo?["NSObject"] as? TriggerRow { expandedTriggers.remove(trigger.item.path) }

    guard !isReloading, let session = notification.userInfo?["NSObject"] as? Session else { return }

    collapsed.insert(session.id)
  }
}

/// A row with Mail's separator when the style shows the last response: a hairline under the row from the title's leading edge, left out beside a selected row.
/// A menu's row is highlighted as `MenuRowView` is.
private final class SidebarRowView: NSTableRowView {
  private let separators: Bool
  private let isMenu: Bool

  override var isSelected: Bool {
    didSet { needsDisplay = true }
  }
  override var isNextRowSelected: Bool {
    didSet { needsDisplay = true }
  }

  override var isEmphasized: Bool {
    get { isMenu || super.isEmphasized }
    set { super.isEmphasized = newValue }
  }

  init(separators: Bool, isMenu: Bool) {
    self.separators = separators
    self.isMenu = isMenu
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarRowView is built in code") }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard separators, !isSelected, !isNextRowSelected, let cell = subviews.lazy.compactMap({ $0 as? SidebarCell }).first else { return }

    let leading = cell.convert(cell.title.frame.origin, to: self).x
    let thickness = 1 / (window?.backingScaleFactor ?? 2)
    NSColor.separatorColor.setFill()
    NSRect(x: leading, y: bounds.maxY - thickness, width: bounds.maxX - leading, height: thickness).fill()
  }
}

/// The sidebar's outline handles Return and places the disclosure triangle on the row's title line.
private final class SidebarOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}
  var onResign: () -> Void = {}
  /// Where a session row's title line starts below the row's top, and its height.
  var titleLine: (top: Double, height: Double) = (0, 0)

  var isFocused: Bool { window?.firstResponder === self }

  override func selectAll(_ sender: Any?) {
    let sessions = IndexSet((0..<numberOfRows).filter { item(atRow: $0) is Session })
    selectRowIndexes(sessions, byExtendingSelection: false)
  }

  override func keyDown(with event: NSEvent) {
    guard event.keyCode == 36 || event.keyCode == 76 else { return super.keyDown(with: event) }

    onReturn()
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()

    if resigned { Task { @MainActor in onResign() } }

    return resigned
  }

  override func frameOfOutlineCell(atRow row: Int) -> NSRect {
    var frame = super.frameOfOutlineCell(atRow: row)

    guard !frame.isEmpty, item(atRow: row) is Session else { return frame }

    frame.origin.y = rect(ofRow: row).minY + titleLine.top + (titleLine.height - frame.height) / 2
    return frame
  }
}

/// A section header of a sidebar or list popover; the source list styles its label.
final class SidebarHeaderCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarHeaderCell")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let label = cellLabel()
    textField = label
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarHeaderCell is built in code") }
}

/// A session's row. The style picks its parts: the title after its status dot, with a worktree symbol beside it, then the
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height.
private final class SidebarCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
  private static let dotImage: NSImage = {
    let image = NSImage(size: NSSize(width: 6, height: 6), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(ovalIn: rect).fill()
      return true
    }
    image.isTemplate = true
    return image
  }()
  /// Closing text as a row shows it, by the text it came from, so a refresh parses only what changed.
  private static let previews = {
    let cache = NSCache<NSString, NSString>()
    cache.countLimit = 500
    return cache
  }()
  let title = sidebarLabel()
  /// The status dot, a tinted view over the title's indented first line: a label draws a text attachment in its text color.
  private let dot = NSImageView()
  /// The title's first-line indent, the dot's room.
  private var titleIndent = 0.0
  private let worktree = NSImageView()
  private let prompt = sidebarLabel(.secondaryLabelColor)
  private let preview = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle()
  private var size = NSTableView.RowSizeStyle.default
  private var session: Session?

  /// Update the title when the row's selection changes.
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { showTitle() }
  }

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    worktree.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: String(localized: .sidebarWorktree))
    worktree.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
    worktree.contentTintColor = .tertiaryLabelColor
    title.maximumNumberOfLines = 1
    title.lineBreakMode = .byTruncatingTail
    dot.wantsLayer = true

    for view in [title, dot, worktree, prompt, preview] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarCell is built in code") }

  private static var lineHeights: [Double: Double] = [:]

  /// A label's own line height, which runs a point above the layout manager's default at some sizes, so a second line would not fit.
  static func lineHeight(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double {
    let points = style.textPoints(size)

    if let height = lineHeights[points] { return height }

    let label = NSTextField(labelWithString: "Xg")
    label.font = .systemFont(ofSize: points)
    lineHeights[points] = label.cell!.cellSize.height
    return lineHeights[points]!
  }

  /// The lines of text each part takes: title, prompt, response; zero for a part the style hides.
  private static func lineCounts(_ style: SidebarStyle) -> [Int] { [1, style.showsPrompt ? 1 : 0, style.responseLines] }

  /// What the session is doing, else its closing text on one line without Markdown.
  private static func previewText(_ session: Session) -> String {
    if !session.activityText.isEmpty { return session.activityText }

    guard let closing = session.closing else { return "" }

    let source = String(closing.prefix(600)) as NSString

    if let cached = previews.object(forKey: source) { return cached as String }

    let lines = (source as String).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).trimmingPrefix(while: { $0 == "#" }) }
    let joined = lines.joined(separator: " ")
    let text = (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? joined
    previews.setObject(text as NSString, forKey: source)
    return text
  }

  /// The last prompt on one line, empty for an untitled session, whose title is its prompt already.
  private static func promptText(_ session: Session) -> String {
    guard session.appTitle != nil || session.customTitle != nil else { return "" }

    return session.lastPrompt?.withoutPasteTags.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
  }

  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double {
    if style.titleOnly { return sidebarMetrics(size).rowHeight }

    // 9 points above and below the text.
    return 18 + textHeight(style, size)
  }

  /// Where the first line starts below the row's top, centering the text in the row.
  static func top(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { (height(style, size) - textHeight(style, size)) / 2 }

  private static func textHeight(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double {
    let counts = lineCounts(style).filter { $0 > 0 }
    return Double(counts.reduce(0, +)) * lineHeight(style, size) + 2 * Double(counts.count - 1)
  }

  override func layout() {
    super.layout()

    guard session != nil else { return }

    let lineHeight = Self.lineHeight(style, size)
    let counts = Self.lineCounts(style)
    let leading = 2.0
    let trailing = bounds.width - 4
    var top = Self.top(style, size)
    let titleRight = trailing - (worktree.isHidden ? 0 : 15)
    // A label's fitting width leaves out the first line's indent, which makes room for the dot.
    let titleWidth = min(ceil(title.fittingSize.width + titleIndent), titleRight - leading)

    title.frame = NSRect(x: leading, y: top, width: max(0, titleWidth), height: lineHeight)
    let font = title.font ?? .systemFont(ofSize: style.textPoints(size))
    let baseline = top + (lineHeight - font.ascender + font.descender) / 2 + font.ascender
    let dotSize = dot.image?.size ?? .zero
    dot.frame = NSRect(x: leading, y: round(baseline - font.capHeight / 2 - dotSize.height / 2), width: dotSize.width, height: dotSize.height)
    worktree.frame = NSRect(x: title.frame.maxX + 3, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
    top += title.frame.height + 2

    for (label, count) in zip([prompt, preview], counts.dropFirst()) where count > 0 {
      label.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Double(count) * lineHeight)
      top += label.frame.height + 2
    }
  }

  func show(_ session: Session, style: SidebarStyle, size: NSTableView.RowSizeStyle) {
    self.style = style
    self.size = size
    self.session = session
    let font = NSFont.systemFont(ofSize: style.textPoints(size))
    let text = Self.previewText(session)
    let lastPrompt = Self.promptText(session)

    preview.font = font

    worktree.isHidden = session.worktree == nil
    worktree.toolTip = session.worktree.map { String(localized: .sidebarWorktreeNamed(name: $0)) }

    prompt.isHidden = !style.showsPrompt
    prompt.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    prompt.stringValue = lastPrompt
    preview.isHidden = style.responseLines == 0
    preview.maximumNumberOfLines = style.responseLines
    preview.lineBreakMode = style.responseLines == 1 ? .byTruncatingTail : .byWordWrapping
    preview.stringValue = text
    toolTip = [lastPrompt.isEmpty ? "" : "> " + tooltipText(lastPrompt), updatedText(session.lastActive, now: .now), tooltipText(text)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    showTitle()
    needsLayout = true
  }

  /// The title after its status dot.
  private func showTitle() {
    guard let session else { return }

    let selected = backgroundStyle == .emphasized
    let points = style.textPoints(size)
    let font = NSFont.systemFont(ofSize: points)
    let titleFont = style.responseLines > 0 ? NSFont.boldSystemFont(ofSize: points) : font
    let titleColor = selected ? NSColor.alternateSelectedControlTextColor : session.isArchived ? .secondaryLabelColor : .labelColor
    let status = SidebarStatus(session)
    let color: NSColor?

    switch status {
    case .waiting: color = .systemOrange
    case .working: color = .systemGray
    case .unread, .idle: color = session.isUnread ? .systemBlue : nil
    }

    dot.isHidden = color == nil
    dot.image = color == nil ? nil : Self.dotImage
    dot.contentTintColor = color
    dot.setAccessibilityLabel(status.title)
    if let layer = dot.layer {
      if status == .working && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        if layer.animation(forKey: "pulse") == nil {
          let pulse = CABasicAnimation(keyPath: "opacity")
          pulse.fromValue = 1.0
          pulse.toValue = 0.4
          pulse.duration = 0.75
          pulse.autoreverses = true
          pulse.repeatCount = .infinity
          pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          layer.add(pulse, forKey: "pulse")
        }
      } else {
        layer.removeAnimation(forKey: "pulse")
      }
    }

    let titleParagraph = NSMutableParagraphStyle()
    titleParagraph.lineBreakMode = .byTruncatingTail
    titleIndent = dot.image.map { $0.size.width + ceil((" " as NSString).size(withAttributes: [.font: titleFont]).width) } ?? 0
    titleParagraph.firstLineHeadIndent = titleIndent
    title.font = titleFont
    title.attributedStringValue = NSAttributedString(string: session.rowTitle, attributes: [.font: titleFont, .foregroundColor: titleColor, .paragraphStyle: titleParagraph])
    // A dot that comes or goes changes the title's width.
    needsLayout = true
  }
}

/// A frame-laid label for a sidebar row; the row sets its lines and wrapping.
@MainActor
private func sidebarLabel(_ color: NSColor = .labelColor) -> NSTextField {
  let label = NSTextField(labelWithString: "")
  label.textColor = color
  label.cell?.truncatesLastVisibleLine = true
  return label
}
