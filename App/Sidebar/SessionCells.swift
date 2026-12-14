import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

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

/// The dot before a session's name, tinted by its status.
@MainActor private let statusDotImage: NSImage = {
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
final class SidebarCell: NSTableCellView {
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
  private var style = SidebarStyle.standard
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
    case .waiting: color = StatusMark.waiting.color
    case .working: color = StatusMark.running.color
    case .idle where isFailedAgent: color = StatusMark.failed.color
    case .unread, .idle: color = session.isUnread ? StatusMark.unread.color : nil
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

/// A row with Mail's separator when the style shows the last response: a hairline under the row from the title's leading edge, left out beside a selected row.
/// A menu's row is highlighted as `MenuRowView` is.
final class SidebarRowView: NSTableRowView {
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
