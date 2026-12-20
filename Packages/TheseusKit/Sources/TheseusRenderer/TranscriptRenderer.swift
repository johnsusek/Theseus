import AppKit
import ClaudeEngine
import TheseusCore

/// What a running mark in the transcript marks: the running turn, a turn that has ended while background agents run on, a tool
/// call, or a subagent.
public enum RunningMark {
  case turn, agentsTurn, tool, agent
}

/// Turns one element into the attributed text the transcript holds for it.
@MainActor
public struct TranscriptRenderer {
  /// The text container's width, which decides where prompt bubbles start and how wide tables can be.
  public var columnWidth: CGFloat
  /// Where the transcript shows. The Activity panel ends long diff lines at the column's edge with an ellipsis instead of wrapping them.
  public var scope = TranscriptScope.conversation
  /// Makes the view attachment for a task list or a permission request.
  public var card: (TranscriptElement) -> NSTextAttachment = { _ in NSTextAttachment() }
  /// The moving mark of something running.
  public var mark: (RunningMark) -> NSTextAttachment = { _ in NSTextAttachment() }
  /// The running turn's timer, with a chevron after it when it heads a group that is open (true) or closed (false).
  public var clock: (Date, Bool?) -> NSTextAttachment = { _, _ in NSTextAttachment() }
  public var thumbnail: (Thumbnail, NSSize) -> NSTextAttachment = { _, _ in NSTextAttachment() }
  /// Makes the view attachment for a prompt's image at an index among its images.
  public var promptImage: ([Thumbnail], Int) -> NSTextAttachment = { _, _ in NSTextAttachment() }
  /// Makes the view attachment for a file attached to a prompt, the tile the prompt field showed for it.
  public var promptFile: (URL) -> NSTextAttachment = { _ in NSTextAttachment() }
  /// An image SendUserFile showed, drawn no wider than the column.
  public var picture: (SentFile, CGFloat) -> NSTextAttachment = { _, _ in NSTextAttachment() }
  /// A file SendUserFile attached, as a card.
  public var sentFile: (SentFile) -> NSTextAttachment = { _ in NSTextAttachment() }

  public init(columnWidth: CGFloat = TranscriptStyle.columnWidth) {
    self.columnWidth = columnWidth
  }

  private var secondary: [NSAttributedString.Key: Any] { [.font: TranscriptStyle.font, .foregroundColor: NSColor.secondaryLabelColor] }

  /// The element's text, ended by a newline. Empty for an element with nothing to show, such as a reply that is only an opening code fence.
  public func attributedString(for element: TranscriptElement) -> NSAttributedString {
    var paragraphs = paragraphs(for: element)
    guard !paragraphs.isEmpty else { return NSAttributedString() }

    paragraphs[0].restyle { $0.paragraphSpacingBefore += element.spacing }

    if let slot = element.box {
      var isRow = false

      if case .tool = element.kind { isRow = true }

      // A row keeps the border's padding above and below it. Its detail follows directly, so it pads only under itself.
      // TextKit 2 puts line spacing above a line, and the font's ascender clears its capitals by more than its descender drops,
      // so a row moves that excess from its top padding to its bottom to center its capitals between the dividers.
      let font = TranscriptStyle.font
      let shift = isRow ? ((TranscriptStyle.lineSpacing + font.ascender - font.capHeight + font.descender) / 2).rounded() : 0
      paragraphs[0].restyle { $0.paragraphSpacingBefore += isRow ? Decoration.boxPadding - shift : 0 }
      paragraphs[paragraphs.count - 1].restyle { $0.paragraphSpacing += Decoration.boxPadding + shift }

      for index in paragraphs.indices {
        paragraphs[index].decoration.box = Decoration.Box(isFirst: slot.isFirst && index == 0, isLast: slot.isLast && index == paragraphs.count - 1, topGap: slot.isFirst && index == 0 ? element.spacing : 0, hasDivider: (isRow && !slot.isFirst && index == 0) || paragraphs[index].decoration.box?.hasDivider == true)
      }
    }

    return paragraphs.joined(terminated: true)
  }

  /// What a permission card shows of the tool call it asks about.
  public func permissionBody(_ body: PermissionPrompt.Body) -> NSAttributedString {
    switch body {
    case .diff(let lines, let language):
      diffLines(lines, language: language, inset: 0).joined(terminated: false)
    case .code(let text, let language):
      codeLines(text.components(separatedBy: "\n"), language: language, inset: 0, color: .labelColor).joined(terminated: false)
    case .markdown(let text):
      Markdown.paragraphs(text, style: MarkdownStyle(font: NSFont.systemFont(ofSize: 13), lineSpacing: 3)).joined(terminated: false)
    case .text(let text):
      TranscriptStyle.text(text, font: NSFont.systemFont(ofSize: 13))
    }
  }

  private func paragraphs(for element: TranscriptElement) -> [Paragraph] {
    let inset = element.box == nil ? 0 : Decoration.boxInset

    switch element.kind {
    case .prompt(let text, let images, let files, _, let isExpanded):
      guard !images.isEmpty || !files.isEmpty else { return bubble(text, id: element.id, isExpanded: isExpanded) }

      var bubble = text.isEmpty ? [] : bubble(text, id: element.id, isExpanded: isExpanded)

      if !bubble.isEmpty { bubble[0].restyle { $0.paragraphSpacingBefore += 6 } }

      return [promptAttachments(images, files: files)] + bubble
    case .notice(let symbol, let text, _, let link, let action, let isWarning):
      let content = NSMutableAttributedString(attributedString: TranscriptStyle.symbol(symbol, pointSize: 11, in: TranscriptStyle.callout, color: isWarning ? .systemOrange : .secondaryLabelColor))
      content.append(TranscriptStyle.text("  " + text, font: TranscriptStyle.callout, color: isWarning ? .labelColor : .secondaryLabelColor))

      if let action { content.append(TranscriptStyle.text("  " + action, font: TranscriptStyle.callout)) }

      let linked = action ?? text

      if let link { content.addAttributes(Markdown.linkAttributes(link), range: NSRange(location: content.length - (linked as NSString).length, length: (linked as NSString).length)) }

      return [line(content)]
    case .reply(let text), .thought(let text):
      return Markdown.paragraphs(text, style: MarkdownStyle(font: TranscriptStyle.font, lineSpacing: TranscriptStyle.lineSpacing, width: columnWidth))
    case .activity(let text, let since):
      let content = NSMutableAttributedString(attachment: mark(.turn))
      content.append(NSAttributedString(string: " \(text)  ", attributes: secondary))
      content.append(NSAttributedString(attachment: clock(since, nil)))
      return [line(content)]
    case .tool(let row):
      return toolRow(row, inset: inset)
    case .group(let group):
      let content = NSMutableAttributedString()

      // The clock is last on the line, so it draws the chevron after its own changing width.
      if let activity = group.activity {
        content.append(NSAttributedString(attachment: mark(.turn)))
        content.append(NSAttributedString(string: " \(activity.text)  ", attributes: secondary))
        content.append(NSAttributedString(attachment: clock(activity.since, group.isExpanded)))
        return [line(content, toggle: group.id)]
      }

      content.append(NSAttributedString(string: group.summary, attributes: secondary))

      // A file named last reads as a row's target does.
      if !group.file.isEmpty {
        let length = (group.file as NSString).length
        content.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: content.length - length, length: length))
        content.addAttribute(.kern, value: targetGap, range: NSRange(location: content.length - length - 1, length: 1))
      }

      content.append(delta(added: group.added, removed: group.removed))
      content.append(chevron(isOpen: group.isExpanded))
      return thumbnails(group.thumbnails, after: content, inset: inset, toggle: group.id)
    case .detail(let blocks):
      return detail(blocks, inset: inset)
    case .shell(let command, let output):
      var lines = output.isEmpty ? [String(localized: "transcript.noOutput", bundle: .module)] : output.components(separatedBy: "\n")
      let language = output.isEmpty ? nil : codeLanguage(ofOutput: output)

      if lines.count > 16 { lines = lines.prefix(16) + [String(format: String(localized: "transcript.moreLines", bundle: .module), (lines.count - 16).formatted())] }

      let commandLines = command.map { Markdown.codeLines($0, language: "bash", left: 0, right: 0, before: 0, width: columnWidth) } ?? []
      return commandLines + Markdown.codeLines(lines.joined(separator: "\n"), language: language, left: 0, right: 0, before: commandLines.isEmpty ? 0 : 6, color: .secondaryLabelColor, width: columnWidth, symbol: "apple.terminal")
    case .question(let questions):
      var paragraphs: [Paragraph] = []

      for (index, item) in questions.enumerated() {
        var question = line(TranscriptStyle.text(item.question), indent: inset + 6)
        question.restyle { $0.paragraphSpacingBefore = index == 0 ? 4 : 12 }
        paragraphs.append(question)

        guard let answer = item.answer else { continue }

        var reply = line(NSAttributedString(string: answer, attributes: secondary), indent: inset + 6)
        reply.restyle { $0.paragraphSpacingBefore = 2 }
        paragraphs.append(reply)
      }

      // A call with no questions has nothing to space.
      if !paragraphs.isEmpty { paragraphs[paragraphs.count - 1].restyle { $0.paragraphSpacing += 4 } }
      return paragraphs
    case .image(let image):
      var paragraph = line(NSAttributedString(attachment: picture(image, columnWidth)))
      paragraph.base[.fitsColumn] = true
      return [paragraph]
    case .file(let file):
      return [line(NSAttributedString(attachment: sentFile(file)))]
    case .review(let card):
      return review(card, inset: inset)
    case .status(let text):
      let content = NSMutableAttributedString(attachment: mark(.agentsTurn))
      content.append(NSAttributedString(string: " " + text, attributes: secondary))
      return [line(content)]
    case .ask(let text, let isExpanded):
      let content = NSMutableAttributedString(attributedString: TranscriptStyle.text(text))
      content.append(chevron(isOpen: isExpanded))
      return [line(content, toggle: element.id)]
    case .heading(let text, let date):
      return [heading(text, date: date, turn: element.turn)]
    case .attachments(let images, let files):
      return [promptAttachments(images, files: files)]
    case .gallery(let images):
      return [tileGrid(images, inset: inset)]
    case .tasks, .permission, .nextStep, .footer, .page, .widget, .sendNow:
      return [line(NSAttributedString(attachment: card(element)))]
    }
  }

  /// "2:14 PM  Add the Activity panel", cut to one line, as a link that shows the turn in the conversation.
  private func heading(_ text: String, date: Date?, turn: Int?) -> Paragraph {
    let time = date.map { $0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute()) }
    let content = NSMutableAttributedString(string: [time, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  "), attributes: secondary)
    let textRange = NSRange(location: content.length - (text as NSString).length, length: (text as NSString).length)

    if let time { content.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: 0, length: (time as NSString).length)) }

    fitTarget(content, target: textRange, width: columnWidth - 1)

    if let turn, let link = URL(string: "\(turnLinkScheme):\(turn)") { content.addAttribute(.link, value: link, range: NSRange(location: 0, length: content.length)) }

    var paragraph = line(content)
    paragraph.base[.fitsColumn] = true
    paragraph.decoration.rule = .above
    return paragraph
  }

  private func line(_ content: NSAttributedString, indent: CGFloat = 0, toggle: String? = nil) -> Paragraph {
    var base: [NSAttributedString.Key: Any] = [.paragraphStyle: TranscriptStyle.paragraph(indent: indent, tail: indent, lineSpacing: TranscriptStyle.lineSpacing), .font: TranscriptStyle.font]

    if let toggle { base[.toggle] = toggle }

    return Paragraph(content: content, base: base)
  }

  /// A prompt's images and then its other files in a row that ends at the column's right edge, where its bubble ends.
  private func promptAttachments(_ images: [Thumbnail], files: [URL]) -> Paragraph {
    let gap = NSAttributedString(string: " ", attributes: secondary)
    let attachments = images.indices.map { promptImage(images, $0) } + files.map(promptFile)
    let content = NSMutableAttributedString()

    for (index, attachment) in attachments.enumerated() {
      if index > 0 { content.append(gap) }

      content.append(NSAttributedString(attachment: attachment))
    }

    // An attachment with bounds of its own gets no view, so the row is measured from the sizes its views take.
    let width = images.reduce(0) { $0 + TranscriptStyle.promptImageSize($1).width } + CGFloat(files.count) * TranscriptStyle.promptFileSide + CGFloat(attachments.count - 1) * ceil(gap.size().width)
    return Paragraph(content: content, base: [.paragraphStyle: TranscriptStyle.paragraph(indent: max(columnWidth - width - 1, 0)), .font: TranscriptStyle.font, .fitsColumn: true])
  }

  /// A prompt's lines share one rounded fill that hugs the column's right edge. Each line is a paragraph, drawn as a slice of the fill.
  /// A prompt longer than `foldedLines` wrapped lines shows its first ones, the last two fading, and "Show more", as the desktop app does.
  /// A session the prompt @-mentions, written `@[Title]` outside code, reads as a chip with its title that opens it.
  private func mentionChips(_ line: NSAttributedString) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: line)

    for match in line.string.matches(of: /@\[([^\]\[\n]{1,120})\]/).reversed() {
      let range = NSRange(match.range, in: line.string)
      guard result.attribute(.inlineCode, at: range.location, effectiveRange: nil) == nil, let link = URL(string: sessionLinkScheme + ":" + (String(match.1).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")) else { continue }

      let chip = NSMutableAttributedString(string: String(match.1), attributes: [.font: TranscriptStyle.font, .foregroundColor: NSColor.labelColor, .inlineCode: true, .link: link])
      chip.padChip(after: chip.length - 1)
      result.replaceCharacters(in: range, with: chip)

      result.padChip(after: range.location - 1)
    }

    return result
  }

  private func bubble(_ text: String, id: String, isExpanded: Bool) -> [Paragraph] {
    let textWidth = columnWidth - Decoration.bubbleLead - 2 * Decoration.bubbleInset - 1
    var lines: [NSAttributedString] = []
    var wrapped: [[NSAttributedString]] = []
    var count = 0

    // A folded prompt needs only enough wrapped lines to know it folds, so a long paste is not styled and typeset in full.
    for source in text.split(separator: "\n", omittingEmptySubsequences: false) {
      guard isExpanded || count <= Self.foldsAfter else { break }

      let line = mentionChips(Markdown.codeSpans(String(source), font: TranscriptStyle.font, color: .labelColor))
      let pieces = Markdown.lineRanges(line, width: textWidth, limit: isExpanded ? .max : Self.foldsAfter + 1 - count).map { line.attributedSubstring(from: $0) }
      lines.append(line)
      wrapped.append(pieces)
      count += pieces.count
    }

    let isLong = count > Self.foldsAfter
    var more: NSAttributedString?

    if isLong, !isExpanded {
      var kept: [NSMutableAttributedString] = []
      // Where each shown piece sits: its paragraph and its range there.
      var pieces: [(paragraph: Int, range: NSRange)] = []

      // Whole lines while they fit, then the start of the line the fold cuts.
      for line in wrapped where pieces.count < Self.foldedLines {
        let joined = NSMutableAttributedString()

        for piece in line.prefix(Self.foldedLines - pieces.count) {
          pieces.append((kept.count, NSRange(location: joined.length, length: piece.length)))
          joined.append(piece)
        }

        kept.append(joined)
      }

      // The last two lines fade into the fold.
      for (piece, color) in zip(pieces.suffix(2), [NSColor.secondaryLabelColor, .tertiaryLabelColor]) { kept[piece.paragraph].addAttribute(.foregroundColor, value: color, range: piece.range) }

      lines = kept
      more = TranscriptStyle.text(String(localized: "transcript.showMore", bundle: .module))
    } else if isLong {
      more = TranscriptStyle.text(String(localized: "transcript.showLess", bundle: .module))
    }

    let all = lines + (more.map { [$0] } ?? [])
    let width = all.map { $0.size().width }.max() ?? 0
    let indent = TranscriptStyle.bubbleIndent(textWidth: width, columnWidth: columnWidth)
    let padding = Decoration.Fill.bubble.padding
    let lineSpacing = TranscriptStyle.lineSpacing + 1

    return all.enumerated().map { index, text in
      let isFirst = index == 0
      let isLast = index == all.count - 1
      let isMore = more != nil && isLast
      // TextKit 2 puts the line spacing above each line, the first included.
      let style = TranscriptStyle.paragraph(before: isFirst ? padding - lineSpacing : isMore ? 8 : 0, after: isLast ? padding : 0, indent: indent, tail: Decoration.bubbleInset, lineSpacing: lineSpacing)
      // Tab stops count from the column's left edge and run out after twelve, so a tab in a bubble pushed right would break its line.
      // These start at the bubble's text, every 28 points as the lines were measured.
      style.tabStops = (1...24).map { NSTextTab(textAlignment: .left, location: indent + CGFloat($0) * 28) }
      style.defaultTabInterval = 28
      let decoration = Decoration(fill: .bubble, roundsTop: isFirst, roundsBottom: isLast)
      var base: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .decoration: DecorationValue(decoration), .bubbleWidth: width, .font: TranscriptStyle.font, .foregroundColor: NSColor.labelColor]

      // Where the fold falls depends on how the lines wrap.
      if isLong { base[.fitsColumn] = true }

      if isMore { base[.toggle] = "\(id)/more" }

      return Paragraph(content: text, base: base)
    }
  }

  /// A prompt folds once it runs past this many wrapped lines, and then shows `foldedLines` of them.
  private static let foldsAfter = 12
  private static let foldedLines = 9

  /// "Read TerminalView.swift", "Running swift test": a gray verb, what it acted on, line counts, and a chevron.
  private func toolRow(_ row: ToolRow, inset: CGFloat) -> [Paragraph] {
    let content = NSMutableAttributedString()

    if row.state == .running || row.state == .waiting {
      content.append(NSAttributedString(attachment: mark(row.agent == nil ? .tool : .agent)))
      content.append(NSAttributedString(string: " ", attributes: secondary))
    }

    // A finished row keeps its verb as written, such as a command's description, and a checkmark says it is done.
    if row.state == .completed {
      content.append(TranscriptStyle.symbol("checkmark", pointSize: 11, weight: .medium))
      content.append(NSAttributedString(string: " ", attributes: secondary))
    }

    content.append(NSAttributedString(string: row.verb, attributes: secondary))

    let verbEnd = content.length

    // The desktop app sets what a row acted on a little apart from its verb.
    if !row.target.isEmpty { content.append(TranscriptStyle.text(" " + row.target)) }

    if !row.target.isEmpty { content.addAttribute(.kern, value: targetGap, range: NSRange(location: content.length - (row.target as NSString).length - 1, length: 1)) }

    let targetEnd = content.length

    if !row.note.isEmpty { content.append(NSAttributedString(string: "  " + row.note, attributes: secondary)) }

    content.append(delta(added: row.added, removed: row.removed))

    // A call that did not do its work says so in its verb.
    if row.state == .failed { content.append(TranscriptStyle.text("  " + String(localized: "transcript.row.failed", bundle: .module), color: .systemRed)) }

    if row.state == .waiting { content.append(NSAttributedString(string: "  " + String(localized: "transcript.row.needsApproval", bundle: .module), attributes: secondary)) }

    if row.state == .stopped { content.append(NSAttributedString(string: "  " + String(localized: "transcript.row.stopped", bundle: .module), attributes: secondary)) }

    if row.opens { content.append(chevron(isOpen: row.isExpanded)) }

    fitTarget(content, target: NSRange(location: verbEnd + 1, length: targetEnd - verbEnd - 1), width: columnWidth - inset - 32 - thumbnailsWidth(min(row.thumbnails.count, 4)))
    var paragraphs = thumbnails(row.thumbnails, after: content, inset: inset, toggle: row.opens ? row.id : row.agent.map { openAgentPrefix + $0 } ?? row.file.map { openFilePrefix + $0 })
    paragraphs[0].base[.fitsColumn] = true

    if !row.tooltip.isEmpty { paragraphs[0].base[.toolTip] = row.tooltip }

    return paragraphs
  }

  /// Cuts the `target` range of a one-line row from its end, behind an ellipsis, until the row fits in `width`.
  private func fitTarget(_ content: NSMutableAttributedString, target: NSRange, width: CGFloat) {
    guard target.length > 0, ceil(content.size().width) > width else { return }

    let attributes = content.attributes(at: target.location, effectiveRange: nil)
    let full = (content.string as NSString).substring(with: target)
    let line = { (count: Int) -> NSMutableAttributedString in
      let cut = NSMutableAttributedString(attributedString: content)
      cut.replaceCharacters(in: target, with: NSAttributedString(string: String(full.prefix(count)) + "\u{2026}", attributes: attributes))
      return cut
    }
    var low = 0
    var high = full.count

    while low < high {
      let middle = (low + high + 1) / 2

      if ceil(line(middle).size().width) <= width { low = middle } else { high = middle - 1 }
    }

    content.setAttributedString(line(low))
  }

  /// "Code review High effort, 6 findings" over the findings grouped by file. A finding is a badge, its title and a chevron, and opens to its full text.
  private func review(_ card: ReviewCard, inset: CGFloat) -> [Paragraph] {
    let font = NSFont.systemFont(ofSize: 14)
    let header = NSMutableAttributedString(attributedString: TranscriptStyle.text(String(localized: "transcript.codeReview", bundle: .module), font: font))
    header.append(TranscriptStyle.text(" " + card.heading, font: font, color: .secondaryLabelColor))
    var paragraphs = [line(header, indent: inset)]
    let badges = card.findings.map(badge)
    let badgeStart = inset + 22
    let textStart = badgeStart + max(48, badges.map { ceil($0?.size().width ?? 0) }.max() ?? 0) + 14
    var files: [String] = []

    paragraphs[0].restyle { $0.paragraphSpacingBefore += 4; $0.paragraphSpacing = 10 }

    for finding in card.findings where !files.contains(finding.file) { files.append(finding.file) }

    for file in files {
      var heading = line(TranscriptStyle.text(file, font: font, color: .secondaryLabelColor), indent: inset)
      heading.restyle { $0.paragraphSpacingBefore = paragraphs.count == 1 ? 10 : 16 }

      if paragraphs.count == 1 { heading.decoration.box = Decoration.Box(hasDivider: true) }

      paragraphs.append(heading)

      for (index, finding) in card.findings.enumerated() where finding.file == file {
        let content = NSMutableAttributedString()
        let color: NSColor = finding.outcome == "fixed" ? .tertiaryLabelColor : .labelColor

        if let badge = badges[index] { content.append(badge) }

        content.append(TranscriptStyle.text("\t" + finding.title + "\t", font: font, color: color))
        content.append(TranscriptStyle.symbol(finding.isExpanded ? "chevron.down" : "chevron.right", pointSize: 9, weight: .semibold, in: font))

        var row = line(content, indent: badgeStart, toggle: finding.id)
        row.restyle {
          $0.headIndent = textStart
          $0.tailIndent = -(inset + 6)
          $0.paragraphSpacingBefore = 10
          $0.tabStops = [NSTextTab(textAlignment: .left, location: textStart), NSTextTab(textAlignment: .right, location: columnWidth - inset - 8)]
        }
        row.base[.fitsColumn] = true
        paragraphs.append(row)
        guard finding.isExpanded, !finding.detail.isEmpty else { continue }

        var detail = Markdown.paragraphs(finding.detail, style: MarkdownStyle(font: NSFont.systemFont(ofSize: 13), color: .secondaryLabelColor, lineSpacing: 3, left: textStart, right: inset + 6, width: columnWidth))
        // Blank or whitespace-only text parses to no paragraphs.
        if !detail.isEmpty { detail[0].restyle { $0.paragraphSpacingBefore += 6 } }
        paragraphs += detail
      }
    }

    return paragraphs
  }

  /// "Fixed" in green once a finding is fixed, otherwise its severity: "Important" in orange, "Nit" or "Pre-existing" in gray, on a rounded chip.
  private func badge(_ finding: ReviewFinding) -> NSAttributedString? {
    var text: String
    var color = NSColor.secondaryLabelColor

    switch (finding.outcome, finding.severity) {
    case ("fixed", _):
      text = String(localized: "transcript.badge.fixed", bundle: .module)
      color = .systemGreen
    case (_, "important"):
      text = String(localized: "transcript.badge.important", bundle: .module)
      color = .systemOrange
    case (_, "nit"):
      text = String(localized: "transcript.badge.nit", bundle: .module)
    case (_, "pre_existing"):
      text = String(localized: "transcript.badge.preExisting", bundle: .module)
    default:
      return nil
    }

    let badge = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: color, .inlineCode: true])
    badge.padChip(after: badge.length - 1)
    return badge
  }

  /// A row's line with up to four small images its calls returned, at the column's right edge.
  private func thumbnails(_ thumbnails: [Thumbnail], after content: NSMutableAttributedString, inset: CGFloat, toggle: String?) -> [Paragraph] {
    guard !thumbnails.isEmpty else { return [line(content, indent: inset, toggle: toggle)] }

    let thumbnails = Array(thumbnails.prefix(4))
    let gap = NSAttributedString(string: " ", attributes: secondary)
    content.append(NSAttributedString(string: "\t", attributes: secondary))

    for (index, thumbnail) in thumbnails.enumerated() {
      if index > 0 { content.append(gap) }

      content.append(NSAttributedString(attachment: self.thumbnail(thumbnail, TranscriptStyle.thumbnailSize)))
    }

    // A right tab measures a view attachment by its placeholder image, so a left tab starts the images their own width from the edge.
    let width = thumbnailsWidth(thumbnails.count)
    var paragraph = line(content, indent: inset, toggle: toggle)
    paragraph.restyle { $0.tabStops = [NSTextTab(textAlignment: .left, location: columnWidth - inset - width)] }
    paragraph.base[.fitsColumn] = true
    return [paragraph]
  }

  /// Images on lines from the row's start, wrapping at the column's edge, at View > Image Size.
  private func tileGrid(_ thumbnails: [Thumbnail], inset: CGFloat) -> Paragraph {
    let gap = NSAttributedString(string: " ", attributes: secondary)
    let content = NSMutableAttributedString()

    for (index, thumbnail) in thumbnails.enumerated() {
      if index > 0 { content.append(gap) }

      content.append(NSAttributedString(attachment: self.thumbnail(thumbnail, TranscriptStyle.tileSize(thumbnail, width: columnWidth - inset - 1))))
    }

    return Paragraph(content: content, base: [.paragraphStyle: TranscriptStyle.paragraph(before: 6, after: 6, indent: inset, lineSpacing: 6), .font: TranscriptStyle.font, .fitsColumn: true])
  }

  /// The width `count` thumbnails and the spaces between them take at a row's right edge.
  private func thumbnailsWidth(_ count: Int) -> CGFloat {
    guard count > 0 else { return 0 }

    let gap = ceil(NSAttributedString(string: " ", attributes: secondary).size().width)
    return CGFloat(count) * (TranscriptStyle.thumbnailSize.width + gap) - gap
  }

  /// "  +12 -3", or nothing for a call that changed no lines.
  private func delta(added: Int, removed: Int) -> NSAttributedString {
    guard added > 0 || removed > 0 else { return NSAttributedString() }

    // The Activity panel's counts sit 2 pt under the file name.
    let font = scope == .activity ? NSFont.monospacedDigitSystemFont(ofSize: TranscriptStyle.digits.pointSize - 2, weight: .regular) : TranscriptStyle.digits
    let result = NSMutableAttributedString(string: "  ", attributes: [.font: font])
    result.append(lineDeltaText(added: added, removed: removed, font: font))
    return result
  }

  private func chevron(isOpen: Bool) -> NSAttributedString {
    let result = NSMutableAttributedString(string: "  ", attributes: secondary)
    result.append(TranscriptStyle.symbol(isOpen ? "chevron.down" : "chevron.right", pointSize: 9, weight: .semibold))
    return result
  }

  private func detail(_ blocks: [DetailBlock], inset: CGFloat) -> [Paragraph] {
    var paragraphs: [Paragraph] = []

    for block in blocks {
      let before = paragraphs.isEmpty ? 0.0 : 8.0
      var added: [Paragraph]

      switch block {
      case .command(let text):
        added = Markdown.codeLines(text, language: "bash", left: inset, right: inset, before: before)
      case .output(let text, let language):
        added = codeLines(text.components(separatedBy: "\n"), language: language, inset: inset, color: .labelColor)
      case .diff(let lines, let file, let link, let plus, let minus):
        added = diffLines(lines, language: file.flatMap(codeLanguage(ofFile:)), inset: inset)

        // The file's name heads its patch, with the patch's usual gap under it.
        if let file, !added.isEmpty {
          let header = NSMutableAttributedString(attributedString: TranscriptStyle.text(file, font: NSFont.systemFont(ofSize: 13)))

          if let link { header.addAttributes([.link: link, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.tertiaryLabelColor], range: NSRange(location: 0, length: header.length)) }

          header.append(delta(added: plus, removed: minus))
          added[0].restyle { $0.paragraphSpacingBefore += 8 }
          added.insert(line(header, indent: inset), at: 0)
        }
      case .report(let text):
        added = Markdown.paragraphs(text, style: MarkdownStyle(font: NSFont.systemFont(ofSize: 13), color: .secondaryLabelColor, lineSpacing: 3, left: inset, right: inset, width: columnWidth))
      case .more(let id, let hidden):
        added = [line(TranscriptStyle.text(String(format: String(localized: "transcript.showMoreLines", bundle: .module), hidden.formatted()), font: TranscriptStyle.callout, color: .secondaryLabelColor), indent: inset, toggle: id)]
      case .less(let id):
        added = [line(TranscriptStyle.text(String(localized: "transcript.showFewerLines", bundle: .module), font: TranscriptStyle.callout, color: .secondaryLabelColor), indent: inset, toggle: id)]
      case .note(let text):
        added = [line(TranscriptStyle.text(text, font: TranscriptStyle.callout, color: .secondaryLabelColor), indent: inset)]
      }

      // The command block took its spacing above, under its padding.
      if case .command = block {} else if !added.isEmpty {
        added[0].restyle { $0.paragraphSpacingBefore += before }
      }

      paragraphs += added
    }

    return paragraphs
  }

  /// Monospaced lines, colored as `language`.
  private func codeLines(_ lines: [String], language: String?, inset: CGFloat, color: NSColor) -> [Paragraph] {
    CodeHighlighter.lines(lines, language: language, font: TranscriptStyle.code, color: color).map { text in
      Paragraph(content: text, base: [.paragraphStyle: TranscriptStyle.paragraph(indent: inset + 10, tail: inset + 4, lineSpacing: TranscriptStyle.codeLineSpacing), .font: TranscriptStyle.code, .foregroundColor: color])
    }
  }

  /// Patch lines without their `+`, `-` or space. Added and removed lines get a tinted row with a bar at its leading edge.
  /// After a hunk header, or in a new file, each line follows its number in the file: the new number, or the old one for a removed line.
  private func diffLines(_ lines: [String], language: String?, inset: CGFloat) -> [Paragraph] {
    let font = scope == .activity ? TranscriptStyle.activityDiff : TranscriptStyle.code
    let fills: [Character: Decoration.Fill] = ["+": .added, "-": .removed]
    var rows: [(number: Int?, text: String, fill: Decoration.Fill?, isGap: Bool)] = []
    var next: (old: Int, new: Int)? = lines.allSatisfy { $0.hasPrefix("+") } ? (1, 1) : nil

    for line in lines {
      if let match = line.prefixMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)/) {
        // The first hunk's header only sets the numbers; a later one leaves a gap where lines were skipped.
        if !rows.isEmpty { rows.append((nil, "\u{22EF}", nil, true)) }

        next = (Int(match.1) ?? 1, Int(match.2) ?? 1)
        continue
      }

      let marker = line.first
      var number: Int?

      if var counts = next, marker == "+" || marker == "-" || marker == " " {
        number = marker == "-" ? counts.old : counts.new

        if marker != "+" { counts.old += 1 }

        if marker != "-" { counts.new += 1 }

        next = counts
      }

      let isChange = marker.map { fills[$0] != nil || $0 == " " } ?? false
      rows.append((number, isChange ? String(line.dropFirst()) : line, marker.flatMap { fills[$0] }, false))
    }

    let digits = rows.compactMap(\.number).max().map { String($0).count } ?? 0
    let gutter = digits == 0 ? 0 : ceil(TranscriptStyle.text(String(repeating: "0", count: digits), font: font).size().width) + 12
    let start = inset + 10
    var texts = rows.map { _ in NSMutableAttributedString() }

    // The old side, then the new, is highlighted on its own, so a string or comment opened on a removed line cannot run into the added ones.
    // Unchanged lines take the new side's colors.
    for leftOut in [Decoration.Fill.added, .removed] {
      let indices = rows.indices.filter { rows[$0].fill != leftOut }

      for (index, text) in zip(indices, CodeHighlighter.lines(indices.map { rows[$0].text }, language: language, font: font, color: .labelColor)) { texts[index] = text }
    }

    return rows.enumerated().map { index, row in
      let style = TranscriptStyle.paragraph(indent: start + gutter, tail: inset + 4, lineSpacing: TranscriptStyle.codeLineSpacing)
      let content = NSMutableAttributedString()
      let color = row.isGap ? NSColor.tertiaryLabelColor : .labelColor
      style.firstLineHeadIndent = start

      if scope == .activity { style.lineBreakMode = .byTruncatingTail }

      if gutter > 0 {
        style.tabStops = [NSTextTab(textAlignment: .right, location: start + gutter - 12), NSTextTab(textAlignment: .left, location: start + gutter)]
        content.append(TranscriptStyle.text("\t" + (row.number.map(String.init) ?? "") + "\t", font: font, color: .tertiaryLabelColor))
      }

      content.append(row.isGap ? TranscriptStyle.text(row.text, font: font, color: color) : texts[index])
      var base: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .font: font, .foregroundColor: color]

      if let fill = row.fill {
        let isFirst = index == 0 || rows[index - 1].fill != fill
        let isLast = index == rows.count - 1 || rows[index + 1].fill != fill
        base[.decoration] = DecorationValue(Decoration(fill: fill, left: inset, right: inset, roundsTop: isFirst, roundsBottom: isLast))
      }

      return Paragraph(content: content, base: base)
    }
  }
}

/// The room between a row's verb and what it acted on, past the space between them.
private let targetGap: CGFloat = 3
