import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

extension NSTableView {
  /// A folder's row: the folder symbol and its name, which Rename makes editable in place.
  func folderCell(_ folder: SessionFolder) -> SidebarRowCell {
    let cell = rowCell(NSUserInterfaceItemIdentifier("SidebarFolderCell"), followsRowSize: true)
    cell.iconWidth = 18
    cell.show(icon: NSImage(systemSymbolName: "folder", accessibilityDescription: nil))
    cell.show(title: folder.name)
    return cell
  }
}

/// A session's row. The style picks its parts: the title after its status mark, with a worktree symbol beside it, then the
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height, except
/// a row with a question, which shows it in place of the response with a button per choice on one line under it, a row with
/// counted work, which shows a progress bar under its text, and a row whose conversation left something open, which says what
/// on a status line at its foot.
final class SidebarCell: NSTableCellView {
  private static let buttonGap = 6.0
  private static let barGap = 5.0
  private static let barHeight = {
    let bar = NSProgressIndicator()
    bar.style = .bar
    bar.controlSize = .mini
    return ceil(bar.intrinsicContentSize.height)
  }()
  /// The bezel's height: compact metrics pad a button's frame by several points past the bezel it draws.
  private static let buttonHeight = {
    let button = NSButton(title: "X", target: nil, action: nil)
    button.controlSize = .small
    button.prefersCompactControlSizeMetrics = true
    return ceil(button.intrinsicContentSize.height)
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
  private let progress = NSProgressIndicator()
  private let worktree = NSImageView()
  private let fork = NSImageView()
  private let bookmark = BookmarkBadge()
  private let prompt = sidebarLabel(.secondaryLabelColor)
  private let preview = sidebarLabel(.secondaryLabelColor)
  private let status = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle.standard
  private var size = NSTableView.RowSizeStyle.default
  private var session: Session?
  private var question: RowQuestion?
  private var buttons: [NSButton] = []
  private let answers = FadingControlRow()
  /// Counts the sessions the cell has shown, which ends the mark observer of the one before.
  private var markGeneration = 0
  /// Called when the progress bar comes or goes outside a sidebar refresh, so the row takes its new height.
  var onBarChange: () -> Void = {}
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
    fork.image = NSImage(systemSymbolName: "arrow.branch", accessibilityDescription: String(localized: .sidebarFork))
    fork.toolTip = String(localized: .sidebarFork)

    for symbol in [worktree, fork] {
      symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
      symbol.contentTintColor = .tertiaryLabelColor
    }

    title.maximumNumberOfLines = 1
    title.lineBreakMode = .byTruncatingTail
    prompt.maximumNumberOfLines = 1
    prompt.lineBreakMode = .byTruncatingTail
    status.maximumNumberOfLines = 1
    status.lineBreakMode = .byTruncatingTail
    progress.style = .bar
    progress.isIndeterminate = false
    progress.controlSize = .mini
    progress.maxValue = 1
    progress.isHidden = true

    for view in [title, mark, progress, worktree, fork, bookmark, prompt, preview, status, answers] { addSubview(view) }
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
  /// A question adds its line where the style shows no response, then its line of buttons, and counted work its progress bar. A
  /// status line adds one more line under those.
  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle, question: RowQuestion? = nil, hasStatus: Bool = false, hasBar: Bool = false) -> Double {
    let counts = [1, style.showsPrompt ? 1 : 0, style.responseLines].filter { $0 > 0 }
    let base = style.titleOnly ? sidebarMetrics(size).rowHeight : 18 + Double(counts.reduce(0, +)) * lineHeight(style, size) + 2 * Double(counts.count - 1)
    let statusLine = hasStatus ? lineHeight(points: statusPoints(style, size)) + 2 : 0
    let bar = hasBar ? barGap + barHeight : 0

    guard let question else { return base + bar + statusLine }

    let questionLine = style.responseLines == 0 ? lineHeight(style, size) + 2 : 0
    return base + questionLine + buttonGap + buttonHeight + bar + statusLine
  }

  /// Counted work, a task list's steps or background agents, shows a bar under the row's text.
  static func hasBar(_ session: Session) -> Bool { SessionMark(session)?.fraction != nil }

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
    var badgesLeft = badgeRight

    // The bookmark sits at the right edge, the worktree and fork symbols to its left, 16 points apart.
    for badge: NSView in [bookmark, worktree, fork] where !badge.isHidden {
      badge.frame = NSRect(x: badgesLeft - 12, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
      badgesLeft -= 16
    }

    let titleRight = badgesLeft == badgeRight ? trailing : badgesLeft
    let markWidth = mark.isHidden ? 0 : mark.intrinsicContentSize.width
    let titleLeft = mark.isHidden ? leading : leading + markWidth + 4
    let titleWidth = isRenaming ? titleRight - titleLeft : min(ceil(title.fittingSize.width), titleRight - titleLeft)

    mark.frame = NSRect(x: leading, y: top, width: markWidth, height: lineHeight)
    title.frame = NSRect(x: titleLeft, y: top, width: max(0, titleWidth), height: lineHeight)
    top += title.frame.height + 2

    for (label, count) in zip([prompt, preview], counts.dropFirst()) {
      label.isHidden = count == 0

      guard count > 0 else { continue }

      label.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Double(count) * lineHeight)
      top += label.frame.height + 2
    }

    answers.isHidden = buttons.isEmpty
    answers.frame = NSRect(x: leading, y: top - 2 + Self.buttonGap, width: max(0, trailing - leading), height: Self.buttonHeight)

    if !answers.isHidden { top = answers.frame.maxY + 2 }

    progress.frame = NSRect(x: leading, y: top - 2 + Self.barGap, width: max(0, trailing - leading), height: Self.barHeight)

    guard !status.isHidden else { return }

    if !progress.isHidden { top = progress.frame.maxY + 2 }

    status.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Self.lineHeight(points: Self.statusPoints(style, size)))
  }

  @objc private func pressed(_ sender: NSButton) {
    guard let session else { return }

    // The question goes away once the answer lands; until then a second press would answer it twice.
    for button in buttons { button.isEnabled = false }

    sender.cell?.representedObject = RowAnswer(session: session, requestId: question?.requestId, choice: sender.title)
    NSApp.sendAction(#selector(AppActions.answerRow(_:)), to: nil, from: sender)
  }

  /// Puts a button in the row for each of the question's choices, enabled again for a new question.
  private func showButtons(_ question: RowQuestion?) {
    guard question != self.question else { return }

    self.question = question

    buttons = (question?.choices ?? []).map { title in
      let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
      button.controlSize = .small
      button.prefersCompactControlSizeMetrics = true
      return button
    }
    answers.views = buttons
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
    fork.isHidden = !session.isFork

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

    if withMark { showMark() }
  }

  /// The status mark, and for counted work a bar under the text in place of the mark's ring, which is too small to read.
  private func showMark() {
    let shown = session.flatMap { SessionMark($0) }
    let fraction = shown?.fraction
    var look = isRenaming ? nil : shown?.mark

    if fraction != nil { look?.value = nil }

    mark.show(look)
    progress.isHidden = fraction == nil
    progress.doubleValue = fraction ?? 0
    progress.toolTip = shown?.mark.label
    progress.setAccessibilityLabel(shown?.mark.label)
  }

  /// Keeps the mark current in an observer of its own, started outside the sidebar's, so a running session's new messages redraw
  /// its mark without laying out the whole sidebar again. It ends once the cell shows another session.
  private func followMark() {
    markGeneration += 1
    let generation = markGeneration

    Task { @MainActor [weak self] in
      guard let self else { return }

      keepCurrent(self) { cell in
        guard cell.markGeneration == generation, cell.session != nil else { return }

        let hadBar = !cell.progress.isHidden
        cell.showMark()
        cell.needsLayout = true

        // Outside the observer, so the heights the sidebar reads for every row don't become this cell's to follow.
        if hadBar == cell.progress.isHidden { Task { @MainActor in cell.onBarChange() } }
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
