import AppKit
import TheseusCore

struct MarkdownStyle: Hashable {
  var font = NSFont.systemFont(ofSize: 15)
  var color = NSColor.labelColor
  var lineSpacing = 3.0
  /// Space kept clear on each side of every block.
  var left = 0.0
  var right = 0.0
  /// The column's width. Tables wider than it wrap their cells.
  var width = CGFloat.infinity
  /// The text ends inside a code fence that has not closed, as while a reply streams it.
  var endsInOpenFence = false
}

/// Markdown as styled paragraphs: headings, lists, quotes, fenced code on a rounded background, tables as tab-stopped rows.
@MainActor
enum Markdown {
  private struct Chunk: Hashable {
    var text: String
    var style: MarkdownStyle
  }

  private struct Table {
    var identity: Int
    var columns: [PresentationIntent.TableColumn]
    /// A row's cells by column. An empty cell has no entry.
    var rows: [(identity: Int, isHeader: Bool, cells: [Int: NSAttributedString])] = []
    var left: CGFloat
    var quoteBars: [CGFloat]
  }

  private static var cache: [Chunk: [Paragraph]] = [:]
  /// The cached chunks, oldest first.
  private static var cached: [Chunk] = []
  private static var cachedBytes = 0
  /// The last chunk cached as the end of a reply, which grows while the reply streams.
  private static var tail: Chunk?
  private static let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)

  /// Parses `source` in chunks and keeps them, so a reply that grows as it streams only parses its last chunk again.
  /// Of a last chunk that grows, only the newest version is kept; keeping each would hold a long code block once per delta.
  static func paragraphs(_ source: String, style: MarkdownStyle = MarkdownStyle()) -> [Paragraph] {
    let (chunks, endsInOpenFence) = split(extended(source))
    var result: [Paragraph] = []

    // The older half goes, so the replies on screen keep theirs.
    if cachedBytes > 4_000_000 {
      for key in cached.prefix(cached.count / 2) where cache.removeValue(forKey: key) != nil { cachedBytes -= key.text.utf8.count }

      cached.removeFirst(cached.count / 2)
    }

    // A reference link's definition can sit in another chunk, so each chunk that may use one is parsed with all of them. Few replies
    // have one, and matching every line on each streamed delta adds up.
    let definitions = source.contains("]:") ? chunks.flatMap { $0.split(separator: "\n").filter { $0.wholeMatch(of: /\s{0,3}\[[^\]^][^\]]*\]:\s*\S.*/) != nil } }.joined(separator: "\n") : ""

    for (index, chunk) in chunks.enumerated() {
      var chunkStyle = style
      chunkStyle.endsInOpenFence = endsInOpenFence && index == chunks.count - 1
      let usesDefinitions = !definitions.isEmpty && !chunkStyle.endsInOpenFence && chunk.contains("]")
      let text = usesDefinitions ? chunk + "\n\n" + definitions : chunk
      let key = Chunk(text: text, style: chunkStyle)
      var parsed = cache[key] ?? parse(text, style: chunkStyle)

      if cache[key] == nil {
        if index == chunks.count - 1 {
          if let tail, text.hasPrefix(tail.text), cache.removeValue(forKey: tail) != nil {
            cachedBytes -= tail.text.utf8.count

            if let stale = cached.lastIndex(of: tail) { cached.remove(at: stale) }
          }

          tail = key
        }

        cache[key] = parsed
        cached.append(key)
        cachedBytes += text.utf8.count
      }

      // The first block sits flush with what is above it; a code block keeps only its own padding.
      if result.isEmpty, !parsed.isEmpty {
        let padding = parsed[0].decoration.fill.map(\.padding) ?? 0
        parsed[0].restyle { $0.paragraphSpacingBefore = padding }
      }

      // A list ends at a chunk's end, so the room a list leaves under it is added here.
      if index > 0, !parsed.isEmpty, let last = chunks[index - 1].split(separator: "\n").last, last.wholeMatch(of: /\s*([-*+]|\d+[.)])\s.*|\s+\S.*/) != nil, text.prefixMatch(of: /\s*([-*+]|\d+[.)])\s/) == nil {
        parsed[0].restyle { $0.paragraphSpacingBefore += listGap }
      }

      result += parsed
    }

    return result
  }

  /// Rewrites what Foundation's parser leaves as text: footnote references become superscript numbers and their definitions a
  /// numbered list under a rule at the end, and `<kbd>` keys become code spans. Fenced code is left alone.
  static func extended(_ source: String) -> String {
    guard source.contains("[^") || source.contains("<kbd>") else { return source }

    var lines: [String] = []
    var notes: [(label: String, text: String)] = []
    var references: [Int] = []
    var fence = MarkdownFence()

    for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      if fence.consume(line) != .prose {
        lines.append(String(line))
        continue
      }

      if let match = line.wholeMatch(of: /\s{0,3}\[\^([^\]\s]+)\]:\s*(.*)/) {
        notes.append((String(match.1), String(match.2)))
        continue
      }

      if line.contains("[^") { references.append(lines.count) }

      lines.append(String(line).replacing(/<kbd>(.*?)<\/kbd>/) { "`\($0.1)`" })
    }

    guard !notes.isEmpty else { return lines.joined(separator: "\n") }

    var order: [String] = []
    let digits = Array("\u{2070}\u{00B9}\u{00B2}\u{00B3}\u{2074}\u{2075}\u{2076}\u{2077}\u{2078}\u{2079}")
    let labels = Set(notes.map(\.label))

    for index in references {
      lines[index] = lines[index].replacing(/\[\^([^\]\s]+)\]/) { match in
        let label = String(match.1)
        guard labels.contains(label) else { return String(match.0) }

        if !order.contains(label) { order.append(label) }

        return String(String(order.firstIndex(of: label)! + 1).map { digits[Int(String($0))!] })
      }
    }

    // Notes nothing refers to still show, after the ones that are referred to.
    order += notes.map(\.label).filter { !order.contains($0) }
    let list = order.enumerated().compactMap { index, label in notes.first { $0.label == label }.map { "\(index + 1). \($0.text)" } }
    return (lines + ["", "---", ""] + list).joined(separator: "\n")
  }

  /// Splits at blank lines that end a top-level block: outside a code fence, and before a line that is not indented.
  static func chunks(of source: String) -> [String] { split(source).chunks }

  private static func split(_ source: String) -> (chunks: [String], endsInOpenFence: Bool) {
    var chunks: [String] = []
    var current: [Substring] = []
    var blanks: [Substring] = []
    var fence = MarkdownFence()

    for line in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      if line.allSatisfy(\.isWhitespace), !fence.isOpen {
        blanks.append(line)
        continue
      }

      if !blanks.isEmpty, !current.isEmpty, line.first?.isWhitespace == false {
        chunks.append(current.joined(separator: "\n"))
        current = []
      } else {
        current += current.isEmpty ? [] : blanks
      }

      blanks = []
      current.append(line)

      _ = fence.consume(line)
    }

    if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }

    return (chunks, fence.isOpen)
  }

  /// A code block still streaming past this many lines shows plain, without buttons, until its fence closes.
  /// Each delta would otherwise highlight the whole block again, twice for light and dark, and rewrite every line, which carries the code for its buttons.
  private static let plainGrowingLines = 100

  private static let blockSpacing = 12.0
  /// Extra room under a list.
  private static let listGap = 10.0

  private static func parse(_ text: String, style: MarkdownStyle) -> [Paragraph] {
    let parsed: AttributedString

    do {
      parsed = try AttributedString(markdown: text, options: options)
    } catch {
      log.error("Markdown did not parse; showing it as plain text: \(error.localizedDescription, privacy: .public)")
      return [Paragraph(content: TranscriptStyle.text(text, font: style.font, color: style.color), base: [.paragraphStyle: TranscriptStyle.paragraph(before: blockSpacing, indent: style.left, tail: style.right, lineSpacing: style.lineSpacing)])]
    }

    var paragraphs: [Paragraph] = []
    var blocks: [(intent: PresentationIntent?, runs: [AttributedString.Runs.Run])] = []
    var seenItems: Set<Int> = []
    var table: Table?
    var wasListItem = false

    for run in parsed.runs {
      if let last = blocks.indices.last, blocks[last].intent == run.presentationIntent {
        blocks[last].runs.append(run)
      } else {
        blocks.append((run.presentationIntent, [run]))
      }
    }

    for block in blocks {
      let components = Array((block.intent?.components ?? []).reversed())
      var left = style.left
      var quoteBars: [CGFloat] = []
      var listStart: CGFloat?
      var isOrdered = false
      var marker: String?
      var font = style.font
      var before = blockSpacing
      var cell: (table: Int, columns: [PresentationIntent.TableColumn], row: Int, column: Int, isHeader: Bool)?
      var code = false
      var language: String?
      var isRule = false

      for component in components {
        switch component.kind {
        case .blockQuote:
          quoteBars.append(left)
          left += 14
        case .orderedList, .unorderedList:
          isOrdered = component.kind == .orderedList
          listStart = left
          left += 36
        case .listItem(let ordinal):
          // Only an item's first block carries its marker.
          marker = seenItems.insert(component.identity).inserted ? (isOrdered ? "\(ordinal)." : "\u{2022}") : nil
        case .header(let level):
          font = NSFont.systemFont(ofSize: [1: 20.0, 2: 17, 3: 15][level] ?? style.font.pointSize, weight: level < 3 ? .bold : .semibold)
          before = 18
        case .codeBlock(let languageHint):
          code = true
          language = languageHint
        case .thematicBreak:
          isRule = true
        case .table(let columns):
          cell = (component.identity, columns, 0, 0, false)
        case .tableHeaderRow:
          cell?.row = component.identity
          cell?.isHeader = true
        case .tableRow:
          cell?.row = component.identity
        case .tableCell(let column):
          cell?.column = column
        default:
          break
        }
      }

      if let cell {
        if table?.identity != cell.table {
          paragraphs += table.map { rows($0, style: style) } ?? []
          table = Table(identity: cell.table, columns: cell.columns, left: left, quoteBars: quoteBars)

          // An item that opens with a table shows its marker on a line of its own above it.
          if let marker, let listStart { paragraphs.append(listLine(NSMutableAttributedString(), marker: marker, listStart: listStart, left: left, before: before, font: font, isOrdered: isOrdered, style: style)) }
        }

        var rows = table?.rows ?? []

        if rows.last?.identity != cell.row { rows.append((cell.row, cell.isHeader, [:])) }

        rows[rows.count - 1].cells[cell.column] = inline(parsed, runs: block.runs, font: cell.isHeader ? NSFont.systemFont(ofSize: style.font.pointSize, weight: .semibold) : style.font, color: style.color)
        table?.rows = rows
        continue
      }

      paragraphs += table.map { rows($0, style: style) } ?? []
      table = nil

      if marker != nil, wasListItem { before = 4 }

      if listStart == nil, wasListItem { before += listGap }

      wasListItem = listStart != nil
      var decoration = Decoration(quoteBars: quoteBars)

      if code {
        // An item that opens with a code block shows its marker on a line of its own above it.
        if let marker, let listStart {
          paragraphs.append(listLine(NSMutableAttributedString(), marker: marker, listStart: listStart, left: left, before: before, font: font, isOrdered: isOrdered, style: style))
          before = 4
        }

        let source = block.runs.map { String(parsed[$0.range].characters) }.joined()
        let code = source.hasSuffix("\n") ? String(source.dropLast()) : source
        let isPlain = style.endsInOpenFence && code.utf8.count(where: { $0 == UInt8(ascii: "\n") }) >= plainGrowingLines
        paragraphs += codeLines(code, language: isPlain ? nil : language, left: left, right: style.right, before: before, color: style.color, quoteBars: quoteBars, width: style.width, hasButtons: !isPlain)
        continue
      }

      if isRule {
        decoration.rule = .middle
        decoration.left = left
        decoration.right = style.right
        paragraphs.append(Paragraph(content: TranscriptStyle.text(" ", font: style.font), base: [.paragraphStyle: TranscriptStyle.paragraph(before: before), .decoration: DecorationValue(decoration)]))
        continue
      }

      let content = inline(parsed, runs: block.runs, font: font, color: quoteBars.isEmpty ? style.color : .secondaryLabelColor)

      // Raw HTML blocks keep their line ending, which would leave an empty paragraph behind.
      while content.string.hasSuffix("\n") { content.deleteCharacters(in: NSRange(location: content.length - 1, length: 1)) }

      if let marker, let listStart {
        var line = listLine(content, marker: marker, listStart: listStart, left: left, before: before, font: font, isOrdered: isOrdered, style: style)

        if !quoteBars.isEmpty { line.base[.decoration] = DecorationValue(decoration) }

        paragraphs.append(line)
        continue
      }

      var base: [NSAttributedString.Key: Any] = [.paragraphStyle: TranscriptStyle.paragraph(before: before, indent: left, tail: style.right, lineSpacing: style.lineSpacing), .font: font, .foregroundColor: style.color]

      if !quoteBars.isEmpty { base[.decoration] = DecorationValue(decoration) }

      paragraphs.append(Paragraph(content: content, base: base))
    }

    return paragraphs + (table.map { rows($0, style: style) } ?? [])
  }

  /// A list item's first line: its marker right-aligned in the gutter, then `content` at the item's indent.
  private static func listLine(_ content: NSMutableAttributedString, marker: String, listStart: CGFloat, left: CGFloat, before: CGFloat, font: NSFont, isOrdered: Bool, style: MarkdownStyle) -> Paragraph {
    let paragraph = TranscriptStyle.paragraph(before: before, indent: left, tail: style.right, lineSpacing: style.lineSpacing)
    paragraph.firstLineHeadIndent = listStart
    paragraph.tabStops = [NSTextTab(textAlignment: .right, location: listStart + (isOrdered ? 22 : 18)), NSTextTab(textAlignment: .left, location: left)]
    // A bullet in the text's own weight reads smaller than the desktop app's.
    let markerFont = isOrdered ? style.font : NSFont.systemFont(ofSize: style.font.pointSize, weight: .heavy)
    content.insert(TranscriptStyle.text("\t\(marker)\t", font: markerFont, color: style.color), at: 0)
    return Paragraph(content: content, base: [.paragraphStyle: paragraph, .font: font, .foregroundColor: style.color])
  }

  /// Monospaced lines on one rounded background, a paragraph per line.
  /// With a column `width`, the block is only as wide as its widest line, and its first line leaves room at its end for the
  /// Copy and Run buttons the transcript shows there while the pointer is on the block.
  /// A `symbol`, such as a command output's terminal, is drawn where the buttons would go, and its block spans the column.
  static func codeLines(_ source: String, language: String? = nil, left: CGFloat, right: CGFloat, before: CGFloat, color: NSColor = .labelColor, quoteBars: [CGFloat] = [], width: CGFloat = .infinity, symbol: String? = nil, hasButtons: Bool = true) -> [Paragraph] {
    let lines = source.components(separatedBy: "\n")
    let colored = CodeHighlighter.lines(lines, language: language, font: TranscriptStyle.code, color: color)
    let hasButtons = width.isFinite && symbol == nil && hasButtons
    let trailing = hasButtons ? TranscriptStyle.codeButtonsWidth(language: language) : symbol.flatMap(Decoration.image)?.size.width
    let room = trailing.map { $0 + 16 } ?? 0
    var right = right

    if width.isFinite && symbol == nil {
      let firstWidth = ceil(colored[0].size().width) + room
      let widest = colored.dropFirst().reduce(firstWidth) { max($0, ceil($1.size().width)) }
      right = max(right, width - left - widest - 2 * Decoration.codeInset - 1)
    }

    let block = CodeBlockValue(code: source, language: language)

    return colored.enumerated().map { index, content in
      let isFirst = index == 0
      let isLast = index == lines.count - 1
      let padding = Decoration.Fill.code.padding
      // TextKit 2 puts the line spacing above each line, the first included. The first line wraps short of the buttons or symbol.
      let style = TranscriptStyle.paragraph(before: isFirst ? before + padding - TranscriptStyle.codeLineSpacing : 0, after: isLast ? padding : 0, indent: left + Decoration.codeInset, tail: right + Decoration.codeInset + (isFirst ? room : 0), lineSpacing: TranscriptStyle.codeLineSpacing)
      let decoration = Decoration(fill: .code, left: left, right: right, roundsTop: isFirst, roundsBottom: isLast, quoteBars: quoteBars, symbol: isFirst ? symbol : nil)
      var base: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .decoration: DecorationValue(decoration), .font: TranscriptStyle.code, .foregroundColor: color]

      if width.isFinite { base[.fitsColumn] = true }

      if hasButtons { base[.codeBlock] = block }

      return Paragraph(content: content, base: base)
    }
  }


  /// TextKit 2 has no table layout, so a row is a line per wrapped cell line, with a tab stop per column.
  /// A column is as wide as its widest cell while the table fits the column; otherwise `fit` narrows the widest columns.
  private static func rows(_ table: Table, style: MarkdownStyle) -> [Paragraph] {
    var table = table
    var (widths, words) = measure(table)

    // A table too wide for the column closes up its gaps, then sets its text smaller, down to 11 pt, before it breaks any word.
    let room = style.width - style.right - table.left
    let gaps = CGFloat(max(widths.count - 1, 0))
    let gap = widths.reduce(0, +) + 24 * gaps <= room ? 24.0 : 12.0
    let wordRoom = room - gap * gaps
    let longest = words.reduce(0, +)

    if longest > wordRoom, wordRoom > 0 {
      let scale = max(wordRoom / longest, 11 / style.font.pointSize)
      table.rows = table.rows.map { row in (identity: row.identity, isHeader: row.isHeader, cells: row.cells.mapValues { scaled($0, by: scale) }) }
      (widths, words) = measure(table)
    }

    widths = fit(widths, minimums: words, into: wordRoom)
    var starts: [CGFloat] = []
    var next = table.left

    for width in widths {
      starts.append(next)
      next += width + gap
    }

    // The first column starts the line. A tab there would skip to the second stop, so only a right or centered first column gets one.
    let leadsWithTab = table.columns.first.map { $0.alignment == .right || $0.alignment == .center } ?? false
    let stops = zip(table.columns, zip(starts, widths)).map { column, frame in
      switch column.alignment {
      case .right: NSTextTab(textAlignment: .right, location: frame.0 + frame.1)
      case .center: NSTextTab(textAlignment: .center, location: frame.0 + frame.1 / 2)
      default: NSTextTab(textAlignment: .left, location: frame.0)
      }
    }

    return table.rows.enumerated().map { index, row in
      let cells = table.columns.indices.map { column in row.cells[column].map { lines($0, width: widths[column]) } ?? [] }
      let content = NSMutableAttributedString()
      let isLast = index == table.rows.count - 1
      let style = TranscriptStyle.paragraph(before: index == 0 ? blockSpacing : 4, after: isLast ? 0 : 4, indent: table.left)
      var decoration = Decoration(left: table.left, quoteBars: table.quoteBars)

      style.tabStops = Array(stops.dropFirst(leadsWithTab ? 0 : 1))
      // A line a rounding error too wide would wrap its last word back to the first column.
      style.lineBreakMode = .byClipping

      for line in 0..<max(cells.map(\.count).max() ?? 0, 1) {
        if line > 0 { content.append(NSAttributedString(string: "\u{2028}")) }

        for column in table.columns.indices {
          if column > 0 || leadsWithTab { content.append(NSAttributedString(string: "\t")) }

          if line < cells[column].count { content.append(cells[column][line]) }
        }
      }

      // A rule under every row but the last keeps wrapped rows apart.
      if !isLast { decoration.rule = .below }

      // The row's number keeps two identical rows from reading as one run.
      let copy = "\(index)\u{1F}" + table.columns.indices.map { row.cells[$0]?.string.replacingOccurrences(of: "\u{2028}", with: " ") ?? "" }.joined(separator: "\t")

      return Paragraph(content: content, base: [.paragraphStyle: style, .decoration: DecorationValue(decoration), .font: TranscriptStyle.font, .fitsColumn: true, .copyText: copy])
    }
  }

  /// Column widths that add up to at most `available`, so no column is cut off. Every column is narrowed to one level
  /// and no further than its longest word (or 40 pt, without `minimums`), so the widest columns give up room first and words stay whole.
  /// When even the longest words do not fit, each column gets a share in proportion to its longest word, and words break.
  static func fit(_ widths: [CGFloat], minimums: [CGFloat]? = nil, into available: CGFloat) -> [CGFloat] {
    guard widths.reduce(0, +) > available else { return widths }

    let floors = zip(widths, minimums ?? widths.map { _ in 40 }).map { min($0, $1) }
    let floorSum = floors.reduce(0, +)

    guard floorSum < available else { return floors.map { floor($0 * max(available, 0) / max(floorSum, 1)) } }

    func total(at level: CGFloat) -> CGFloat { zip(widths, floors).reduce(0) { $0 + min(max(level, $1.1), $1.0) } }

    var low = 0.0
    var high = widths.max() ?? 0

    for _ in 0..<40 {
      let level = (low + high) / 2

      if total(at: level) > available { high = level } else { low = level }
    }

    // The search ends a hair under the level, which flooring would turn into a whole point less.
    let level = (low * 100).rounded() / 100

    return zip(widths, floors).map { floor(min(max(level, $0.1), $0.0)) }
  }

  /// Each column's widest cell, and its longest word.
  private static func measure(_ table: Table) -> (widths: [CGFloat], words: [CGFloat]) {
    var widths = [CGFloat](repeating: 0, count: table.columns.count)
    var words = widths

    for row in table.rows {
      for (column, cell) in row.cells where column < widths.count {
        widths[column] = max(widths[column], ceil(cell.size().width))
        words[column] = max(words[column], longestWord(cell))
      }
    }

    return (widths, words)
  }

  /// A cell with every font, inline code's too, made `scale` times its size.
  private static func scaled(_ cell: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: cell)

    result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
      guard let font = value as? NSFont else { return }

      result.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: floor(font.pointSize * scale * 2) / 2) ?? font, range: range)
    }

    return result
  }

  /// The width of a cell's widest run of text between spaces, the narrowest its column can be without breaking a word.
  /// A long path or URL counts for at most 160 pt, so one cell can't take the whole table.
  private static func longestWord(_ cell: NSAttributedString) -> CGFloat {
    let string = cell.string as NSString
    var widest = 0.0
    var location = 0

    while location < string.length {
      let space = string.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: NSRange(location: location, length: string.length - location))
      let end = space.location == NSNotFound ? string.length : space.location

      if end > location { widest = max(widest, ceil(cell.attributedSubstring(from: NSRange(location: location, length: end - location)).size().width)) }

      location = end + max(space.length, 1)
    }

    return min(widest, 160)
  }

  /// A cell's lines when it wraps at `width`, without their trailing spaces.
  private static func lines(_ cell: NSAttributedString, width: CGFloat) -> [NSAttributedString] {
    lineRanges(cell, width: width).map { range in
      let line = NSMutableAttributedString(attributedString: cell.attributedSubstring(from: range))

      while let last = line.string.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) { line.deleteCharacters(in: NSRange(location: line.length - 1, length: 1)) }

      return line
    }
  }

  /// The ranges of the first `limit` lines `text` wraps into at `width`: at a line separator, between words, or inside a word too
  /// long for a line. Empty text is one empty line.
  static func lineRanges(_ text: NSAttributedString, width: CGFloat, limit: Int = .max) -> [NSRange] {
    guard text.length > 0, ceil(text.size().width) > width || text.string.contains("\u{2028}") else { return [NSRange(location: 0, length: text.length)] }

    let typesetter = CTTypesetterCreateWithAttributedString(text)
    var ranges: [NSRange] = []
    var start = 0

    while start < text.length, ranges.count < limit {
      var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))

      if count == 0 { count = max(CTTypesetterSuggestClusterBreak(typesetter, start, Double(width)), 1) }

      ranges.append(NSRange(location: start, length: count))
      start += count
    }

    return ranges
  }

  /// Straight quotes as typographic ones. A quote opens at the start, after a space or after an opening bracket or quote. Text with
  /// JSON in it, such as an API error's body, keeps its straight quotes.
  static func curled(_ text: String, after previous: Character?) -> String {
    if text.contains("{\"") || text.contains("\":") { return text }

    var result = ""
    var before = previous

    for character in text {
      let opens = before.map { $0.isWhitespace || "([{\u{201C}\u{2018}\u{2014}\u{2013}".contains($0) } ?? true

      switch character {
      case "\"": result.append(opens ? "\u{201C}" : "\u{201D}")
      case "'": result.append(opens ? "\u{2018}" : "\u{2019}")
      default: result.append(character)
      }

      before = character
    }

    return result
  }

  /// A line of plain text with its backtick spans set as inline code and its web addresses as links, as the desktop app shows them in a prompt.
  static func codeSpans(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
    let result = NSMutableAttributedString()
    var rest = text[...]
    let plain = { (piece: Substring) in
      let linked = NSMutableAttributedString(string: String(piece), attributes: [.font: font, .foregroundColor: color])

      for match in linkDetector?.matches(in: linked.string, range: NSRange(location: 0, length: linked.length)) ?? [] {
        guard let url = match.url else { continue }

        linked.addAttributes(linkAttributes(url), range: match.range)
      }

      result.append(linked)
    }

    while let match = rest.firstMatch(of: /`([^`]+)`/) {
      plain(rest[..<match.range.lowerBound])

      // Kerning after the character before the span and after its last character makes room for the chip's padding.
      result.padChip(after: result.length - 1)

      let span = NSMutableAttributedString(string: String(match.1), attributes: [.font: NSFont.monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: .regular), .foregroundColor: color, .inlineCode: true])
      span.padChip(after: span.length - 1)
      result.append(span)
      rest = rest[match.range.upperBound...]
    }

    plain(rest)
    return result
  }

  private static let linkDetector: NSDataDetector? = {
    do {
      return try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    } catch {
      log.error("Link detector not made: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()

  /// Web links are blue and links to files gray with a fainter gray underline.
  static func linkAttributes(_ link: URL) -> [NSAttributedString.Key: Any] {
    let web = ["http", "https"].contains(link.scheme)
    return [.link: link, .foregroundColor: web ? NSColor.linkColor : .secondaryLabelColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: web ? NSColor.linkColor : .tertiaryLabelColor]
  }

  private static func inline(_ parsed: AttributedString, runs: [AttributedString.Runs.Run], font: NSFont, color: NSColor) -> NSMutableAttributedString {
    let result = NSMutableAttributedString()

    for run in runs {
      let intent = run.inlinePresentationIntent ?? []
      // A hard break stays inside its paragraph as a line separator. So does a soft one, as in the desktop app:
      // a reply's single newlines are its line breaks, in poems, addresses and lines of right-to-left text.
      let source = String(parsed[run.range].characters)
      let text = intent.contains(.lineBreak) || intent.contains(.softBreak) ? "\u{2028}" : intent.contains(.code) ? source : curled(source, after: result.string.last)
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      var traits = font.fontDescriptor.symbolicTraits

      if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }

      if intent.contains(.emphasized) { traits.insert(.italic) }

      // A code span that is an existing file's absolute path reads as a link to the file, as in the desktop app. A folder's path ends in
      // a slash and stays code, and so does a path with no file behind it, such as a web root's `/style.css`.
      let path = intent.contains(.code) && text.wholeMatch(of: /~?\/\S+[^\/]/) != nil ? URL(filePath: (text as NSString).expandingTildeInPath) : nil
      let file = path.flatMap { FilePaths.target(ofLink: $0, in: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? path : nil }

      if intent.contains(.code), !text.isEmpty, file == nil {
        attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: traits.contains(.bold) ? .semibold : .regular)
        attributes[.inlineCode] = true

        // Kerning after the character before the span and after its last character makes room for the chip's padding.
        if result.length > 0, result.attribute(.inlineCode, at: result.length - 1, effectiveRange: nil) == nil { result.padChip(after: result.length - 1) }

        let span = NSMutableAttributedString(string: text, attributes: attributes)
        span.padChip(after: span.length - 1)
        result.append(span)
        continue
      } else if traits != font.fontDescriptor.symbolicTraits {
        // Strong text is semibold, as in the desktop app; the bold trait itself would draw it heavier.
        var styled = traits.contains(.bold) ? NSFont.systemFont(ofSize: font.pointSize, weight: .semibold) : font

        if traits.contains(.italic) { styled = NSFontManager.shared.convert(styled, toHaveTrait: .italicFontMask) }

        attributes[.font] = styled
      }

      if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }

      if let link = [run.link, run.imageURL, file].compactMap({ $0 }).first(where: isAllowedLink) { attributes.merge(linkAttributes(link)) { $1 } }

      result.append(NSAttributedString(string: text, attributes: attributes))
    }

    return result
  }
}
