import AppKit
import ClaudeWorkspace
import QuartzCore
import TheseusCore

/// A sidebar section's header row. One object per title, so the outline view sees the same item across reloads.
private final class SidebarHeader {
  let title: String

  init(_ title: String) { self.title = title }
}

/// A conversation window's sidebar, with subsessions under their parent. A plain click or Return opens a single selection.
final class SessionSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  /// Posted when the listed sessions change.
  static let listChanged = Notification.Name("SessionSidebarListChanged")
  var onOpen: (Session) -> Void = { _ in }
  /// A title typed in a row; empty goes back to the CLI's own.
  var onRename: (Session, String) -> Void = { _, _ in }
  /// The session whose title is being edited in its row; the rows hold still until the edit ends.
  private var renaming: Session?
  /// The style of the latest `show`, which a rename ending applies.
  private var requestedStyle = SidebarStyle()
  /// The list lost keyboard focus, so rows it held in place may move.
  var onBlur: () -> Void = {}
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
  /// The top-level rows: section headers, or sessions when the list has no headers.
  private var rows: [AnyObject] = []
  /// The sessions under each header, and the subsessions under each session.
  private var nested: [ObjectIdentifier: [Session]] = [:]
  private var headers: [String: SidebarHeader] = [:]
  /// Parents the user closed, by session id; every other parent opens when the rows are rebuilt.
  private var collapsed: Set<String> = []
  /// Section titles the user closed.
  private var collapsedSections: Set<String> = []
  private var isReloading = false
  /// The filter text the rows were last built for. Rows a new filter adds or drops appear at once; others animate.
  private var builtQuery = ""
  /// Set before the view loads for a popover whose rows act like a menu's items.
  var isMenu = false
  private var pointer: PointerSelection?

  /// The listed sessions in sidebar order, each followed by its subsessions, collapsed or not.
  var listedSessions: [Session] {
    func flatten(_ items: [AnyObject]) -> [Session] {
      items.flatMap { item in ((item as? Session).map { [$0] } ?? []) + flatten(nested[ObjectIdentifier(item)] ?? []) }
    }

    return flatten(rows)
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

  /// Lists `roots` and their subsessions in `style`. The rows are rebuilt only when the list or the
  /// style changes; otherwise the visible cells refresh in place. While the list has focus its selection stays where the arrows put it.
  func show(_ roots: [Session], style: SidebarStyle) {
    var rows: [AnyObject] = []
    self.roots = roots
    requestedStyle = style

    guard renaming == nil else { return }

    let layout = sidebarLayout(roots, style: style, query: query, now: .now, topics: GeneralSettings.shared.usesClaudeHelpers ? { SidebarTopics.shared.topics(for: $0) } : nil)
    var nested = layout.children

    for section in layout.sections {
      guard let title = section.title else {
        rows += section.sessions as [AnyObject]
        continue
      }

      let header = headers[title] ?? SidebarHeader(title)
      headers[title] = header
      nested[ObjectIdentifier(header)] = section.sessions
      rows.append(header)
    }

    let size = outline.effectiveRowSizeStyle
    let unchanged = style == self.style && size == rowSize && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && nested.mapValues { $0.map(ObjectIdentifier.init) } == self.nested.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else { return refreshCells(style: style, size: size) }

    let selected = Set(selectedSessions.map(\.id))
    let animates = !self.rows.isEmpty && style == self.style && size == rowSize && query == builtQuery
    let oldRows = self.rows
    let oldNested = self.nested
    let newNested = nested
    self.style = style
    rowSize = size
    builtQuery = query
    outline.titleLine = (SidebarCell.top(style, size), SidebarCell.lineHeight(style, size))
    isReloading = true

    if animates {
      outline.animateChildren(of: nil, oldChildren: { $0.map { oldNested[ObjectIdentifier($0)] ?? [] } ?? oldRows }, newChildren: { $0.map { newNested[ObjectIdentifier($0)] ?? [] } ?? rows }) {
        self.rows = rows
        self.nested = newNested
      }
      refreshCells(style: style, size: size)
    } else {
      self.rows = rows
      self.nested = newNested
      outline.reloadData()
    }

    expand(rows)
    isReloading = false
    NotificationCenter.default.post(name: Self.listChanged, object: self)

    guard !selected.isEmpty else { return selectCurrent() }

    let visibleSelection = IndexSet((0..<outline.numberOfRows).filter { row in
      (outline.item(atRow: row) as? Session).map { selected.contains($0.id) } ?? false
    })

    guard !visibleSelection.isEmpty else { return selectCurrent() }

    outline.selectRowIndexes(visibleSelection, byExtendingSelection: false)
  }

  /// Shows the visible sessions' current state in their cells and fixes the heights of rows whose text changed.
  private func refreshCells(style: SidebarStyle, size: NSTableView.RowSizeStyle) {
    var resized = IndexSet()

    for row in 0..<outline.numberOfRows {
      guard let session = outline.item(atRow: row) as? Session else { continue }

      if outline.rect(ofRow: row).height - outline.intercellSpacing.height != SidebarCell.height(style, size, session) { resized.insert(row) }

      (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell)?.show(session, style: style, size: size)
    }

    if !resized.isEmpty { outline.noteHeightOfRows(withIndexesChanged: resized) }
  }

  /// Opens every header and parent among `items` and below them, except the ones the user closed.
  private func expand(_ items: [AnyObject]) {
    for item in items {
      guard let shown = nested[ObjectIdentifier(item)] else { continue }

      if let session = item as? Session, collapsed.contains(session.id) { continue }

      if let header = item as? SidebarHeader, collapsedSections.contains(header.title) { continue }

      outline.expandItem(item)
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

  /// Edits `session`'s title in its row, opening its parents first; false when the list doesn't show it.
  func beginRename(_ session: Session) -> Bool {
    var ancestor = session.parent

    while let parent = ancestor {
      outline.expandItem(parent)
      ancestor = parent.parent
    }

    let row = outline.row(forItem: session)

    guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { return false }

    outline.scrollRowToVisible(row)
    cell.title.delegate = self
    cell.isRenaming = true

    guard view.window?.makeFirstResponder(cell.title) == true else {
      cell.isRenaming = false
      return false
    }

    renaming = session
    cell.title.currentEditor()?.selectAll(nil)
    return true
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField, let cell = field.superview as? SidebarCell else { return }

    let session = renaming
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    renaming = nil
    cell.isRenaming = false

    // Return or Escape leaves the keyboard in the list; a click elsewhere keeps it where it went.
    if let window = view.window, window.firstResponder === field || (window.firstResponder as? NSText)?.delegate === field { window.makeFirstResponder(outline) }

    if let session, title != session.rowTitle { onRename(session, title) }

    show(roots, style: requestedStyle)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), renaming != nil else { return false }

    renaming = nil
    view.window?.makeFirstResponder(outline)
    return true
  }

  @objc private func clickRow(_ sender: Any?) {
    let modifiers = NSApp.currentEvent?.modifierFlags ?? []
    let row = outline.clickedRow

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

  /// Lets a drag from the button that opened this list's popover pick a session on release.
  func trackPress() {
    trackMenuPress(in: outline, select: { row in
      if outline.item(atRow: row) is Session { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }, open: openSelection)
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

    guard row >= 0, let session = outline.item(atRow: row) as? Session else { return }

    let selected = outline.isRowSelected(row) ? selectedSessions : [session]
    let openItem = menu.addItem(withTitle: String(localized: .menuConversationOpenInNewWindow), action: #selector(ProjectWindowController.openInNewWindow(_:)), keyEquivalent: "")
    openItem.target = commandTarget
    openItem.representedObject = selected
    menu.addItem(.separator())

    for (title, action) in [
      (String(localized: .menuConversationMarkAsRead), #selector(ProjectWindowController.markSessionsRead(_:))),
      (String(localized: .menuConversationPin), #selector(ProjectWindowController.togglePinned(_:))),
      (String(localized: .menuConversationRename), #selector(ProjectWindowController.renameSession(_:))),
      (String(localized: .menuConversationArchive), #selector(ProjectWindowController.toggleArchived(_:)))
    ] {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = commandTarget
      item.representedObject = selected
    }

    if areScratch(selected) {
      menu.addItem(.separator())

      for (title, action) in [
        (String(localized: .changesReveal), #selector(ProjectWindowController.revealSessionFolder(_:))),
        (String(localized: .menuConversationMoveToFolder), #selector(ProjectWindowController.moveToFolder(_:)))
      ] {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = commandTarget
        item.representedObject = selected
      }
    }

    guard selected.contains(where: { $0.agent != nil }) else { return }

    menu.addItem(.separator())
    let stop = menu.addItem(withTitle: String(localized: .agentsStop), action: #selector(ProjectWindowController.stopAgents(_:)), keyEquivalent: "")
    stop.target = commandTarget
    stop.representedObject = selected
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return nested[ObjectIdentifier(item as AnyObject), default: []][index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    nested[ObjectIdentifier(item as AnyObject)] != nil
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is Session })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    guard let session = item as? Session else { return 26 }

    return SidebarCell.height(style, rowSize, session)
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let session = item as? Session else { return nil }

    let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    cell.show(session, style: style, size: rowSize)
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { item is Session ? SidebarRowView(separators: style.responseLines > 0, isMenu: isMenu) : nil }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { collapsed.remove(session.id) }
    if let header = item as? SidebarHeader { collapsedSections.remove(header.title) }
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { collapsed.insert(session.id) }
    if let header = item as? SidebarHeader { collapsedSections.insert(header.title) }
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

/// The dot before a session's or project's name in a list, tinted by its status.
@MainActor let statusDotImage: NSImage = {
  let image = NSImage(size: NSSize(width: 6, height: 6), flipped: false) { rect in
    NSColor.black.setFill()
    NSBezierPath(ovalIn: rect).fill()
    return true
  }
  image.isTemplate = true
  return image
}()

/// A session's row. The style picks its parts: the title after its status dot, with a worktree symbol beside it, then the
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height.
private final class SidebarCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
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
  /// While true the title is plain editable text across the row, and refreshes leave it alone.
  var isRenaming = false {
    didSet {
      guard isRenaming != oldValue else { return }

      title.isEditable = isRenaming
      title.cell?.isScrollable = isRenaming
      title.lineBreakMode = isRenaming ? .byClipping : .byTruncatingTail
      showTitle()
    }
  }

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
    prompt.maximumNumberOfLines = 1
    prompt.lineBreakMode = .byTruncatingTail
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

  /// The lines of text each part takes: title, prompt, response; zero for a part the style hides or the session has no text for.
  private static func lineCounts(_ style: SidebarStyle, _ session: Session) -> [Int] {
    [1, style.showsPrompt && !promptText(session).isEmpty ? 1 : 0, previewText(session).isEmpty ? 0 : style.responseLines]
  }

  /// What the session is doing, else its closing text on one line without Markdown.
  private static func previewText(_ session: Session) -> String {
    if !session.activityText.isEmpty { return session.activityText }

    guard let closing = session.closing else { return "" }

    let source = String(closing.prefix(600)) as NSString

    if let cached = previews.object(forKey: source) { return cached as String }

    // Block Markdown the inline parser leaves as typed: fences, table rules and pipes, headings, quotes and list markers.
    let lines = (source as String).split(whereSeparator: \.isNewline).compactMap { line -> String? in
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      guard !trimmed.hasPrefix("```"), !trimmed.hasPrefix("~~~"), trimmed.wholeMatch(of: /\|?[\s:|-]*-[\s:|-]*\|?/) == nil else { return nil }

      let cells = trimmed.hasPrefix("|") ? trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "  ") : trimmed
      return cells.replacing(/^(?:#+|>+|[-*+]|\d+[.)])\s+/, with: "").replacing(/^\[[ xX]\]\s+/, with: "")
    }
    // Inline HTML such as `<kbd>` renders in the transcript, so a preview shows only its text.
    let joined = lines.joined(separator: " ").replacing(/<\/?(?:kbd|sub|sup|mark|ins|del|u|s|b|i|em|strong|small|br)\s*\/?>/, with: "")
    let text = (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? joined
    previews.setObject(text as NSString, forKey: source)
    return text
  }

  /// The last prompt on one line, empty for an untitled session, whose title is its prompt already.
  private static func promptText(_ session: Session) -> String {
    guard session.appTitle != nil || session.customTitle != nil else { return "" }

    return (session.lastPrompt ?? session.firstPrompt)?.promptLines.joined(separator: " ") ?? ""
  }

  /// A row's height: its lines of text with 9 points above and below.
  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle, _ session: Session) -> Double {
    if style.titleOnly { return sidebarMetrics(size).rowHeight }

    let counts = lineCounts(style, session).filter { $0 > 0 }
    return 18 + Double(counts.reduce(0, +)) * lineHeight(style, size) + 2 * Double(counts.count - 1)
  }

  /// Where the first line starts below the row's top, centering the text in the row.
  static func top(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { style.titleOnly ? (sidebarMetrics(size).rowHeight - lineHeight(style, size)) / 2 : 9 }

  override func layout() {
    super.layout()

    guard let session else { return }

    let lineHeight = Self.lineHeight(style, size)
    let counts = Self.lineCounts(style, session)
    let leading = 2.0
    let trailing = bounds.width - 4
    var top = Self.top(style, size)
    let titleRight = trailing - (worktree.isHidden ? 0 : 15)
    // A label's fitting width leaves out the first line's indent, which makes room for the dot.
    let titleWidth = isRenaming ? titleRight - leading : min(ceil(title.fittingSize.width + titleIndent), titleRight - leading)

    title.frame = NSRect(x: leading, y: top, width: max(0, titleWidth), height: lineHeight)
    let font = title.font ?? .systemFont(ofSize: style.textPoints(size))
    let baseline = top + (lineHeight - font.ascender + font.descender) / 2 + font.ascender
    let dotSize = dot.image?.size ?? .zero
    dot.frame = NSRect(x: leading, y: round(baseline - font.capHeight / 2 - dotSize.height / 2), width: dotSize.width, height: dotSize.height)
    worktree.frame = NSRect(x: title.frame.maxX + 3, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
    top += title.frame.height + 2

    for (label, count) in zip([prompt, preview], counts.dropFirst()) {
      label.isHidden = count == 0

      guard count > 0 else { continue }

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

    prompt.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    prompt.stringValue = lastPrompt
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

    if isRenaming {
      dot.isHidden = true
      title.attributedStringValue = NSAttributedString(string: session.rowTitle, attributes: [.font: title.font ?? .systemFont(ofSize: style.textPoints(size)), .foregroundColor: NSColor.labelColor])
      needsLayout = true
      return
    }

    let selected = backgroundStyle == .emphasized
    let points = style.textPoints(size)
    let font = NSFont.systemFont(ofSize: points)
    let titleFont = style.responseLines > 0 ? NSFont.boldSystemFont(ofSize: points) : font
    let titleColor = selected ? NSColor.alternateSelectedControlTextColor : session.isArchived ? .secondaryLabelColor : .labelColor
    let status = SidebarStatus(session)
    let isFailedAgent = status == .idle && session.agent != nil && session.rowStatus == .failed
    let color: NSColor?

    switch status {
    case .waiting: color = .systemOrange
    case .working: color = .systemGray
    case .idle where isFailedAgent: color = .systemRed
    case .unread, .idle: color = session.isUnread ? .systemBlue : nil
    }

    dot.isHidden = color == nil
    dot.image = color == nil ? nil : statusDotImage
    dot.contentTintColor = color
    dot.setAccessibilityLabel(isFailedAgent ? String(localized: .statusFailed) : status.title)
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
