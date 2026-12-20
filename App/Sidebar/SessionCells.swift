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
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height, except
/// a row with a question, which shows it in place of the response with a button per choice under it, wrapping to more lines, and
/// a row whose conversation left something open, which says what on a status line at its foot.
final class SidebarCell: NSTableCellView {
  private static let buttonGap = 6.0
  private static var buttonWidths: [String: Double] = [:]
  private static let buttonHeight = {
    let button = NSButton(title: "X", target: nil, action: nil)
    button.controlSize = .small
    return button.fittingSize.height
  }()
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
  private let status = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle.standard
  private var size = NSTableView.RowSizeStyle.default
  private var session: Session?
  private var question: RowQuestion?
  private var buttons: [NSButton] = []
  /// A choice's button pressed in the row.
  var onAnswer: (Session, String) -> Void = { _, _ in }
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
    status.maximumNumberOfLines = 1
    status.lineBreakMode = .byTruncatingTail

    for view in [title, mark, worktree, bookmark, prompt, preview, status] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarCell is built in code") }

  private static var lineHeights: [Double: Double] = [:]

  /// A label's own line height, which runs a point above the layout manager's default at some sizes, so a second line would not fit.
  static func lineHeight(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { lineHeight(points: style.textPoints(size)) }

  /// The status line's text, two points under the row's other text.
  static func statusPoints(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { style.textPoints(size) - 2 }

  static func lineHeight(points: Double) -> Double {
    if let height = lineHeights[points] { return height }

    let label = NSTextField(labelWithString: "Xg")
    label.font = .systemFont(ofSize: points)
    lineHeights[points] = label.cell!.cellSize.height
    return lineHeights[points]!
  }

  /// The lines of text each part takes: title, prompt, response; zero for a part the style hides or the session has no text for.
  /// A question takes a line even in a style that hides responses.
  private static func lineCounts(_ style: SidebarStyle, _ session: Session, question: RowQuestion?) -> [Int] {
    let response = question != nil ? max(style.responseLines, 1) : previewText(session).isEmpty ? 0 : style.responseLines
    return [1, style.showsPrompt && !promptText(session).isEmpty ? 1 : 0, response]
  }

  /// Each choice's button frame in a block `width` wide, from the block's top left, wrapping to a new line when the next one would
  /// pass the edge. A button wider than the block takes the whole width and truncates its title.
  private static func buttonFrames(_ choices: [String], width: Double) -> [NSRect] {
    var left = 0.0
    var top = 0.0

    return choices.map { title in
      let measured = buttonWidths[title] ?? {
        let button = NSButton(title: title, target: nil, action: nil)
        button.controlSize = .small
        buttonWidths[title] = button.fittingSize.width
        return button.fittingSize.width
      }()
      let buttonWidth = min(measured, width)

      if left > 0, left + buttonWidth > width {
        left = 0
        top += buttonHeight + buttonGap
      }

      defer { left += buttonWidth + buttonGap }

      return NSRect(x: left, y: top, width: buttonWidth, height: buttonHeight)
    }
  }

  /// What the session is doing, else its closing text.
  private static func previewText(_ session: Session) -> String {
    let activity = session.activityText
    return activity.isEmpty ? closingText(session) : activity
  }

  /// The session's closing text on one line without Markdown.
  static func closingText(_ session: Session) -> String {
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
  static func promptText(_ session: Session) -> String {
    guard session.appTitle != nil || session.customTitle != nil else { return "" }

    return (session.lastPrompt ?? session.firstPrompt)?.promptLines.joined(separator: " ") ?? ""
  }

  /// A row's height: every line the style shows with 9 points above and below, so a row with less text keeps the same height.
  /// A question adds its line where the style shows no response, then its buttons laid out in a row `width` wide. A status line
  /// adds one more line under those.
  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle, question: RowQuestion? = nil, width: Double = 0, hasStatus: Bool = false) -> Double {
    let counts = [1, style.showsPrompt ? 1 : 0, style.responseLines].filter { $0 > 0 }
    let base = style.titleOnly ? sidebarMetrics(size).rowHeight : 18 + Double(counts.reduce(0, +)) * lineHeight(style, size) + 2 * Double(counts.count - 1)
    let statusLine = hasStatus ? lineHeight(points: statusPoints(style, size)) + 2 : 0

    guard let question else { return base + statusLine }

    let questionLine = style.responseLines == 0 ? lineHeight(style, size) + 2 : 0
    let buttons = buttonFrames(question.choices, width: width - 6).last?.maxY ?? 0
    return base + questionLine + buttonGap + buttons + statusLine
  }

  /// Where the first line starts below the row's top, centering the text in the row.
  static func top(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { style.titleOnly ? (sidebarMetrics(size).rowHeight - lineHeight(style, size)) / 2 : 9 }

  override func layout() {
    super.layout()

    guard let session else { return }

    let lineHeight = Self.lineHeight(style, size)
    let counts = Self.lineCounts(style, session, question: question)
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

    let blockTop = top - 2 + Self.buttonGap
    let frames = Self.buttonFrames(question?.choices ?? [], width: trailing - leading)

    for (button, frame) in zip(buttons, frames) { button.frame = frame.offsetBy(dx: leading, dy: blockTop) }

    guard !status.isHidden else { return }

    if let last = frames.last { top = blockTop + last.maxY + 2 }

    status.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Self.lineHeight(points: Self.statusPoints(style, size)))
  }

  @objc private func pressed(_ sender: NSButton) {
    guard let session else { return }

    // The question goes away once the answer lands; until then a second press would answer it twice.
    for button in buttons { button.isEnabled = false }

    onAnswer(session, sender.title)
  }

  /// Puts a button in the row for each of the question's choices, enabled again for a new question.
  private func showButtons(_ question: RowQuestion?) {
    guard question != self.question else { return }

    self.question = question

    for button in buttons { button.removeFromSuperview() }

    buttons = (question?.choices ?? []).map { title in
      let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
      button.controlSize = .small
      button.lineBreakMode = .byTruncatingTail
      addSubview(button)
      return button
    }
  }

  func show(_ session: Session, style: SidebarStyle, size: NSTableView.RowSizeStyle, isBookmarked: Bool) {
    let rebinds = self.session !== session
    self.style = style
    self.size = size
    self.session = session
    bookmark.isHidden = !isBookmarked
    let font = NSFont.systemFont(ofSize: style.textPoints(size))
    let question = session.rowQuestion
    let text = question?.text ?? Self.previewText(session)

    showButtons(question)
    let lastPrompt = Self.promptText(session)
    let statusText = style.hasStatusLine ? session.statusLine() : ""

    preview.font = font
    status.font = .systemFont(ofSize: Self.statusPoints(style, size))
    status.stringValue = statusText
    status.isHidden = statusText.isEmpty

    worktree.isHidden = session.worktree == nil
    worktree.toolTip = session.worktree.map { String(localized: .sidebarWorktreeNamed(name: $0)) }

    prompt.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    prompt.stringValue = lastPrompt
    preview.maximumNumberOfLines = max(style.responseLines, 1)
    preview.lineBreakMode = style.responseLines > 1 ? .byWordWrapping : .byTruncatingTail
    preview.stringValue = text
    toolTip = [lastPrompt.isEmpty ? "" : "> " + tooltipText(lastPrompt), updatedText(session.lastActive, now: .now), tooltipText(text), statusText].filter { !$0.isEmpty }.joined(separator: "\n\n")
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
