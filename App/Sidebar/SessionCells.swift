import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A section header of a sidebar list; the source list styles its label.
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

/// A folder's row: the folder symbol and its name, which Rename makes editable in place.
final class SidebarFolderCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarFolderCell")
  let name = cellLabel()
  private var folder: SessionFolder?

  /// While true the name is editable, and refreshes leave it alone; ending puts the saved name back until the rename lands.
  var isRenaming = false {
    didSet {
      guard isRenaming != oldValue else { return }

      name.isEditable = isRenaming
      name.cell?.isScrollable = isRenaming

      if !isRenaming, let folder { name.stringValue = folder.name }
    }
  }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    icon.translatesAutoresizingMaskIntoConstraints = false
    imageView = icon
    textField = name
    addSubview(icon)
    addSubview(name)
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      icon.widthAnchor.constraint(equalToConstant: 18),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
      name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      name.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarFolderCell is built in code") }

  func show(_ folder: SessionFolder) {
    self.folder = folder

    guard !isRenaming else { return }

    name.stringValue = folder.name
  }
}

/// A session's row. The style picks its parts: the title after its status mark, with a worktree symbol beside it, then the
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height.
final class SidebarCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
  /// Closing text as a row shows it, by the text it came from, so a refresh parses only what changed.
  private static let previews = {
    let cache = NSCache<NSString, NSString>()
    cache.countLimit = 500
    return cache
  }()
  let title = sidebarLabel()
  private let mark = MarkView()
  private let worktree = NSImageView()
  private let bookmark = BookmarkBadge()
  private let prompt = sidebarLabel(.secondaryLabelColor)
  private let preview = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle.standard
  private var size = NSTableView.RowSizeStyle.default
  private var session: Session?
  /// Counts the sessions the cell has shown, which ends the mark observer of the one before.
  private var markGeneration = 0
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

    for view in [title, mark, worktree, bookmark, prompt, preview] { addSubview(view) }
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
    let activity = session.activityText

    if !activity.isEmpty { return activity }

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
    let text: String

    do {
      text = try String(AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)).characters)
    } catch {
      text = joined
    }

    previews.setObject(text as NSString, forKey: source)
    return text
  }

  /// The last prompt on one line, empty for an untitled session, whose title is its prompt already.
  private static func promptText(_ session: Session) -> String {
    guard session.appTitle != nil || session.customTitle != nil else { return "" }

    return (session.lastPrompt ?? session.firstPrompt)?.promptLines.joined(separator: " ") ?? ""
  }

  /// A row's height: every line the style shows with 9 points above and below, so a row with less text keeps the same height.
  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double {
    if style.titleOnly { return sidebarMetrics(size).rowHeight }

    let counts = [1, style.showsPrompt ? 1 : 0, style.responseLines].filter { $0 > 0 }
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
    let badgeRight = bounds.width - 6
    let titleRight = (bookmark.isHidden ? trailing : badgeRight - 16) - (worktree.isHidden ? 0 : 15)
    let markWidth = mark.isHidden ? 0 : mark.intrinsicContentSize.width
    let titleLeft = mark.isHidden ? leading : leading + markWidth + 4
    let titleWidth = isRenaming ? titleRight - titleLeft : min(ceil(title.fittingSize.width), titleRight - titleLeft)

    mark.frame = NSRect(x: leading, y: top, width: markWidth, height: lineHeight)
    title.frame = NSRect(x: titleLeft, y: top, width: max(0, titleWidth), height: lineHeight)
    worktree.frame = NSRect(x: title.frame.maxX + 3, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
    bookmark.frame = NSRect(x: badgeRight - 12, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
    top += title.frame.height + 2

    for (label, count) in zip([prompt, preview], counts.dropFirst()) {
      label.isHidden = count == 0

      guard count > 0 else { continue }

      label.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Double(count) * lineHeight)
      top += label.frame.height + 2
    }
  }

  func show(_ session: Session, style: SidebarStyle, size: NSTableView.RowSizeStyle, isBookmarked: Bool) {
    let rebinds = self.session !== session
    self.style = style
    self.size = size
    self.session = session
    bookmark.isHidden = !isBookmarked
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
    showTitle(withMark: rebinds)
    needsLayout = true

    if rebinds { followMark() }
  }

  /// The title after its status mark.
  private func showTitle(withMark: Bool = true) {
    guard let session else { return }

    let points = style.textPoints(size)
    title.font = style.responseLines > 0 ? .boldSystemFont(ofSize: points) : .systemFont(ofSize: points)
    title.stringValue = session.rowTitle
    // A mark that comes or goes moves the title.
    needsLayout = true

    if withMark { mark.show(isRenaming ? nil : SessionMark(session)?.mark) }
  }

  /// Keeps the mark current in an observer of its own, started outside the sidebar's, so a running session's new messages redraw
  /// its mark without laying out the whole sidebar again. It ends once the cell shows another session.
  private func followMark() {
    markGeneration += 1
    let generation = markGeneration

    Task { @MainActor [weak self] in
      guard let self else { return }

      keepCurrent(self) { cell in
        guard cell.markGeneration == generation, let session = cell.session else { return }

        cell.mark.show(cell.isRenaming ? nil : SessionMark(session)?.mark)
        cell.needsLayout = true
      }
    }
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
