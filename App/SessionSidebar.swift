import AppKit
import ClaudeWorkspace
import QuartzCore

/// A sidebar section's header row. One object per title, so the outline view sees the same item across reloads.
private final class SidebarHeader {
  let title: String

  init(_ title: String) { self.title = title }
}

/// A conversation window's sidebar: the project pull-down, pinned above the project's sessions as `SidebarStyle` lists and draws them,
/// subsessions under their parent, with the window's own session selected. A click or Return opens the session.
final class SessionSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  var onOpen: (Session) -> Void = { _ in }
  var onOpenInNewWindow: (Session) -> Void = { _ in }
  /// Takes the context menu's Pin, Rename and Archive, which carry the clicked row's session.
  weak var commandTarget: AnyObject?
  private var menuSession: Session?
  /// The session of the conversation beside the sidebar, which the selection returns to.
  weak var current: Session? {
    // The conversation re-sets this on every refresh; re-selecting each time would scroll the list back while someone browses it.
    didSet { if current !== oldValue, !outline.isFocused { selectCurrent() } }
  }
  let projectButton = ProjectPullDown()
  private let outline = SidebarOutlineView()
  private var style = SidebarStyle()
  private var rows: [AnyObject] = []
  private var subsessions: [ObjectIdentifier: [Session]] = [:]
  private var headers: [String: SidebarHeader] = [:]
  /// Parents the user closed; every other parent opens when the rows are rebuilt.
  private var collapsed: Set<String> = []
  private var isReloading = false

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    outline.rowSizeStyle = .custom
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.allowsEmptySelection = true
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.onReturn = { [unowned self] in open(outline.selectedRow) }
    outline.onResign = { [unowned self] in if !outline.isFocused { selectCurrent() } }
    outline.setAccessibilityLabel("Sessions")
    outline.menu = NSMenu()
    outline.menu?.delegate = self

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    projectButton.translatesAutoresizingMaskIntoConstraints = false
    projectButton.setContentHuggingPriority(.required, for: .horizontal)
    projectButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let container = NSView()
    container.addSubview(projectButton)
    container.addSubview(scroll)
    NSLayoutConstraint.activate([
      projectButton.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 4),
      // The title lines up with the rows' status dots.
      projectButton.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 15),
      projectButton.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -10),
      scroll.topAnchor.constraint(equalTo: projectButton.bottomAnchor, constant: 4),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
    ])
    view = container
  }

  /// Lists `roots` and their subsessions in `style`. The rows are rebuilt only when the list or the style changes; otherwise the visible
  /// cells refresh in place. While the list has focus its selection stays where the arrows put it.
  func show(_ roots: [Session], style: SidebarStyle) {
    var rows: [AnyObject] = []
    let layout = sidebarLayout(roots, style: style, now: .now)
    let subsessions = layout.children

    for section in layout.sections {
      if let title = section.title {
        let header = headers[title] ?? SidebarHeader(title)
        headers[title] = header
        rows.append(header)
      }

      rows += section.sessions as [AnyObject]
    }

    let unchanged = style == self.style && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && subsessions.mapValues { $0.map(ObjectIdentifier.init) } == self.subsessions.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else {
      for row in 0..<outline.numberOfRows {
        guard let session = outline.item(atRow: row) as? Session else { continue }

        (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell)?.show(session, style: style)
      }

      return
    }

    let selected = outline.isFocused ? outline.item(atRow: outline.selectedRow) as AnyObject? : nil
    self.rows = rows
    self.subsessions = subsessions
    self.style = style
    outline.rowHeight = SidebarCell.height(style)
    outline.titleLine = (SidebarCell.top(style), SidebarCell.lineHeight(style))
    isReloading = true
    outline.reloadData()
    expand(rows.compactMap { $0 as? Session })
    isReloading = false

    guard let selected, outline.row(forItem: selected) >= 0 else { return selectCurrent() }

    outline.selectRowIndexes([outline.row(forItem: selected)], byExtendingSelection: false)
  }

  /// Opens every parent among `sessions` and below them, except the ones the user closed.
  private func expand(_ sessions: [Session]) {
    for session in sessions {
      guard let shown = subsessions[ObjectIdentifier(session)], !collapsed.contains(session.id) else { continue }

      outline.expandItem(session)
      expand(shown)
    }
  }

  private func selectCurrent() {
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
    open(outline.clickedRow)
  }

  private func open(_ row: Int) {
    guard let session = outline.item(atRow: row) as? Session else { return }

    onOpen(session)

    // A session open in another window comes forward there; this list goes back to its own session.
    if session !== current { selectCurrent() }
  }

  /// The row's context menu, resolved to its session when it opens, since rows can move while it is open. It acts on the clicked row
  /// and leaves the selection alone.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    menuSession = outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? Session : nil

    guard let menuSession else { return }

    menu.addItem(withTitle: "Open in New Window", action: #selector(openInNewWindow(_:)), keyEquivalent: "").target = self
    menu.addItem(.separator())

    for (title, action) in [("Pin", #selector(ProjectWindowController.togglePinned(_:))), ("Rename…", #selector(ProjectWindowController.renameSession(_:))), ("Archive", #selector(ProjectWindowController.toggleArchived(_:)))] {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = commandTarget
      item.representedObject = menuSession
    }
  }

  @objc private func openInNewWindow(_ sender: Any?) {
    guard let menuSession else { return }

    onOpenInNewWindow(menuSession)
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let session = item as? Session else { return item == nil ? rows.count : 0 }

    return subsessions[ObjectIdentifier(session)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let session = item as? Session else { return rows[index] }

    return subsessions[ObjectIdentifier(session), default: []][index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Session).map { subsessions[ObjectIdentifier($0)] != nil } ?? false }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Session }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is SidebarHeader ? 26 : outlineView.rowHeight }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: HeaderCell.identifier, owner: nil) as? HeaderCell ?? HeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let session = item as? Session else { return nil }

    let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    cell.show(session, style: style)
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { item is Session ? SidebarRowView(separators: style.responseLines > 0) : nil }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let session = notification.userInfo?["NSObject"] as? Session else { return }

    collapsed.remove(session.id)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let session = notification.userInfo?["NSObject"] as? Session else { return }

    collapsed.insert(session.id)
  }
}

/// A row with Mail's separator when the style shows the last response: a hairline under the row from the title's leading edge, left out beside a selected row.
private final class SidebarRowView: NSTableRowView {
  private let separators: Bool

  override var isSelected: Bool {
    didSet { needsDisplay = true }
  }
  override var isNextRowSelected: Bool {
    didSet { needsDisplay = true }
  }

  init(separators: Bool) {
    self.separators = separators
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

/// The sidebar's outline: Return opens the selected row, losing focus hands the selection back to the window's session, and a
/// disclosure triangle sits on its row's title line.
private final class SidebarOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}
  var onResign: () -> Void = {}
  /// Where a session row's title line starts below the row's top, and its height.
  var titleLine: (top: Double, height: Double) = (0, 0)

  var isFocused: Bool { window?.firstResponder === self }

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

/// A section header; the source list styles its label.
private final class HeaderCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("HeaderCell")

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
  required init?(coder: NSCoder) { fatalError("HeaderCell is built in code") }
}

/// A session's row. The style picks its parts: the title after its status dot, with a worktree symbol and, while hovered, the time beside it, then the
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
  private let date = sidebarLabel(.secondaryLabelColor)
  private let prompt = sidebarLabel(.secondaryLabelColor)
  private let preview = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle()
  private var session: Session?

  /// Update the title when the row's selection changes.
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { showTitle() }
  }

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    worktree.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Worktree")
    worktree.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
    worktree.contentTintColor = .tertiaryLabelColor
    title.maximumNumberOfLines = 1
    title.lineBreakMode = .byTruncatingTail
    dot.wantsLayer = true

    date.isHidden = true
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))

    for view in [title, dot, worktree, date, prompt, preview] { addSubview(view) }
  }

  override func mouseEntered(with event: NSEvent) { showDate(true) }

  override func mouseExited(with event: NSEvent) { showDate(false) }

  private func showDate(_ shown: Bool) {
    date.isHidden = !shown
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarCell is built in code") }

  private static var lineHeights: [Double: Double] = [:]

  /// A label's own line height, which runs a point above the layout manager's default at some sizes, so a second line would not fit.
  static func lineHeight(_ style: SidebarStyle) -> Double {
    let size = style.textPoints

    if let height = lineHeights[size] { return height }

    let label = NSTextField(labelWithString: "Xg")
    label.font = .systemFont(ofSize: size)
    lineHeights[size] = label.cell!.cellSize.height
    return lineHeights[size]!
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

    return session.lastPrompt?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
  }

  static func height(_ style: SidebarStyle) -> Double {
    if style.titleOnly { return systemSidebar.rowHeight }

    // 9 points above and below the text.
    return 18 + textHeight(style)
  }

  /// Where the first line starts below the row's top, centering the text in the row.
  static func top(_ style: SidebarStyle) -> Double { (height(style) - textHeight(style)) / 2 }

  private static func textHeight(_ style: SidebarStyle) -> Double {
    let counts = lineCounts(style).filter { $0 > 0 }
    return Double(counts.reduce(0, +)) * lineHeight(style) + 2 * Double(counts.count - 1)
  }

  override func layout() {
    super.layout()

    guard session != nil else { return }

    let lineHeight = Self.lineHeight(style)
    let counts = Self.lineCounts(style)
    let leading = 2.0
    let trailing = bounds.width - 4
    var top = Self.top(style)
    let dateWidth = date.isHidden ? 0 : ceil(date.fittingSize.width)
    let titleRight = trailing - (dateWidth > 0 ? dateWidth + 6 : 0) - (worktree.isHidden ? 0 : 15)
    // A label's fitting width leaves out the first line's indent, which makes room for the dot.
    let titleWidth = min(ceil(title.fittingSize.width + titleIndent), titleRight - leading)

    date.frame = NSRect(x: trailing - dateWidth, y: top, width: dateWidth, height: lineHeight)
    title.frame = NSRect(x: leading, y: top, width: max(0, titleWidth), height: lineHeight)
    let font = title.font ?? .systemFont(ofSize: style.textPoints)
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

  func show(_ session: Session, style: SidebarStyle) {
    self.style = style
    self.session = session
    let size = style.textPoints
    let font = NSFont.systemFont(ofSize: size)
    let text = Self.previewText(session)

    for label in [date, preview] { label.font = font }

    worktree.isHidden = session.worktree == nil
    worktree.toolTip = session.worktree.map { "Worktree \($0)" }
    date.stringValue = updatedText(session.lastActive, now: .now)
    // A reused cell may land under the pointer, or leave it, without an enter or exit.
    date.isHidden = !(window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false)

    prompt.isHidden = !style.showsPrompt
    prompt.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    prompt.stringValue = Self.promptText(session)
    preview.isHidden = style.responseLines == 0
    preview.maximumNumberOfLines = style.responseLines
    preview.lineBreakMode = style.responseLines == 1 ? .byTruncatingTail : .byWordWrapping
    preview.stringValue = text
    toolTip = text.isEmpty ? session.rowTitle : session.rowTitle + "\n" + text
    showTitle()
    needsLayout = true
  }

  /// The title after its status dot.
  private func showTitle() {
    guard let session else { return }

    let selected = backgroundStyle == .emphasized
    let size = style.textPoints
    let font = NSFont.systemFont(ofSize: size)
    let titleFont = style.responseLines > 0 ? NSFont.boldSystemFont(ofSize: size) : font
    let titleColor = selected ? NSColor.alternateSelectedControlTextColor : session.isArchived ? .secondaryLabelColor : .labelColor
    let status = SidebarStatus(session)
    let color: NSColor?

    switch status {
    case .waiting: color = .systemOrange
    case .working: color = .systemGray
    case .idle: color = session.isUnread ? .systemBlue : nil
    }

    dot.isHidden = color == nil
    dot.image = color == nil ? nil : Self.dotImage
    dot.contentTintColor = color
    dot.setAccessibilityLabel(status == .idle && session.isUnread ? "Unread" : status.title)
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

/// A side pane of a conversation window, in the order the panes sit left to right.
enum SidePane: String, CaseIterable {
  case preview = "Preview", browser = "Browser", desktop = "Desktop"

  /// The width the pane opens at: the last one it was dragged to.
  var width: Double { UserDefaults.standard.object(forKey: "\(rawValue)PaneWidth") as? Double ?? defaultWidth }

  private var defaultWidth: Double {
    switch self {
    case .preview: 480
    case .browser: 520
    case .desktop: 560
    }
  }

  func save(width: Double) { UserDefaults.standard.set(width, forKey: "\(rawValue)PaneWidth") }
}

/// A conversation and the side panes shown attached beside it. A wider window widens the panes, not the transcript.
final class PaneSplitController: NSSplitViewController {
  private let side = NSViewController()
  private let sideSplit = NSSplitView()
  private let sideItem: NSSplitViewItem
  private var shown: [SidePane: NSViewController] = [:]
  /// Panes opened while the conversation was off screen are placed when it comes back, once the split view has a width.
  private var arrangesOnAppear = false

  func isShowing(_ pane: SidePane) -> Bool { shown[pane] != nil }

  init(content: NSView) {
    sideSplit.isVertical = true
    sideSplit.dividerStyle = .thin
    side.view = sideSplit
    sideItem = NSSplitViewItem(viewController: side)
    super.init(nibName: nil, bundle: nil)
    let conversation = NSViewController()
    conversation.view = content
    let conversationItem = NSSplitViewItem(viewController: conversation)
    conversationItem.holdingPriority = .defaultLow + 10
    sideItem.minimumThickness = 320
    sideItem.canCollapse = true
    sideItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(sideItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PaneSplitController is built in code") }

  /// View > Show Sidebar belongs to the window's split, which comes after this one in the responder chain.
  override func responds(to selector: Selector!) -> Bool { selector != #selector(toggleSidebar(_:)) && super.responds(to: selector) }

  override func viewDidAppear() {
    super.viewDidAppear()
    guard arrangesOnAppear else { return }

    arrangesOnAppear = false
    arrange()
  }

  /// Opens `pane` on `controller`'s view at the pane's last width, keeping the other pane's width.
  func show(_ controller: NSViewController, in pane: SidePane) {
    guard shown[pane] !== controller else { return }

    saveWidths()
    controller.removeFromParent()
    controller.view.removeFromSuperview()
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    side.addChild(controller)
    shown[pane] = controller
    arrange()
  }

  /// Closes `pane` and remembers how wide it was dragged.
  func hide(_ pane: SidePane) {
    guard let controller = shown[pane] else { return }

    saveWidths()
    controller.view.removeFromSuperview()
    controller.removeFromParent()
    shown[pane] = nil
    arrange()
  }

  private func saveWidths() {
    for (pane, controller) in shown where controller.view.frame.width > 0 { pane.save(width: controller.view.frame.width) }
  }

  private func arrange() {
    let panes = SidePane.allCases.filter { shown[$0] != nil }

    for (index, pane) in panes.enumerated() where sideSplit.arrangedSubviews.firstIndex(of: shown[pane]!.view) != index {
      sideSplit.insertArrangedSubview(shown[pane]!.view, at: index)
    }

    sideItem.isCollapsed = panes.isEmpty
    guard !panes.isEmpty else { return }

    guard view.window != nil else {
      arrangesOnAppear = true
      return
    }

    let width = panes.reduce(0) { $0 + $1.width } + Double(panes.count - 1) * sideSplit.dividerThickness

    splitView.layoutSubtreeIfNeeded()
    splitView.setPosition(splitView.bounds.width - width - splitView.dividerThickness, ofDividerAt: 0)
    sideSplit.layoutSubtreeIfNeeded()
    var position = 0.0

    for (index, pane) in panes.dropLast().enumerated() {
      position += pane.width
      sideSplit.setPosition(position, ofDividerAt: index)
      position += sideSplit.dividerThickness
    }
  }
}
