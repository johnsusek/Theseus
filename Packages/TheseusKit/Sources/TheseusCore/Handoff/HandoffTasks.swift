import Foundation

extension Handoff {
  /// The top-level list items, in file order, of the sections whose headings name open work. Checked items are left out and an unchecked
  /// box is dropped. An item's wrapped lines join with a space; its nested items and later paragraphs make no task of their own.
  public static func tasks(in markdown: String) -> [HandoffTask] {
    var tasks: [HandoffTask] = []
    var isOpen = false
    var fence: Character?
    /// The item being read: its first paragraph's lines, the column its text starts at, and whether a blank line or nested item ended
    /// that paragraph.
    var item: (lines: [String], column: Int, paragraphEnded: Bool)?

    func finish() {
      if let lines = item?.lines, let found = task(from: lines.filter { !$0.isEmpty }.joined(separator: " ")) { tasks.append(found) }

      item = nil
    }

    for raw in markdown.components(separatedBy: .newlines) {
      let line = raw.replacingOccurrences(of: "\t", with: "    ")
      let indent = line.prefix { $0 == " " }.count
      let body = line.dropFirst(indent)

      // A fence inside an item sits at the item's own indent, which can be 4 or more.
      let fenceIndent = indent < 4 || item != nil

      if let open = fence {
        if fenceIndent, body.hasPrefix(String(repeating: open, count: 3)) { fence = nil }

        continue
      }

      if fenceIndent, let mark = body.first, mark == "`" || mark == "~", body.hasPrefix(String(repeating: mark, count: 3)) {
        fence = mark
        item?.paragraphEnded = true
        continue
      }

      if indent < 4, let title = heading(body) {
        finish()
        isOpen = opens(title)
        continue
      }

      guard isOpen else { continue }

      if body.allSatisfy(\.isWhitespace) {
        item?.paragraphEnded = true
        continue
      }

      if indent < 4, isBreak(body) {
        if let current = item, indent >= current.column { item?.paragraphEnded = true } else { finish() }

        continue
      }

      if let (width, text) = listItem(body) {
        if let current = item, indent >= current.column {
          item?.paragraphEnded = true
          continue
        }

        finish()
        item = ([text.trimmingCharacters(in: .whitespaces)], indent + width, false)
        continue
      }

      guard let current = item else { continue }

      if !current.paragraphEnded {
        item?.lines.append(body.trimmingCharacters(in: .whitespaces))
      } else if indent < current.column {
        finish()
      }
    }

    finish()
    return tasks
  }

  private static func task(from text: String) -> HandoffTask? {
    let lower = text.lowercased()

    if lower.hasPrefix("[x] ") || lower == "[x]" { return nil }

    let text = (text.hasPrefix("[ ] ") || text == "[ ]" ? String(text.dropFirst(3)) : text).trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }

    return HandoffTask(text: text)
  }

  /// An ATX heading's text, without its trailing hashes.
  private static func heading(_ body: Substring) -> String? {
    let hashes = body.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }

    let rest = body.dropFirst(hashes)
    guard rest.isEmpty || rest.first == " " else { return nil }

    return rest.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"(^|\s+)#+$"#, with: "", options: .regularExpression)
  }

  private static func opens(_ heading: String) -> Bool {
    let lower = heading.lowercased()
    let words = #"\b(next|open|todo|to do|broken|flaky|failing|blocked|remaining|left|pending|unfinished|follow-up)\b"#
    return lower.hasPrefix("not ") || lower.range(of: words, options: .regularExpression) != nil
  }

  /// A thematic break such as `---` or `- - -`, which ends the paragraph above it and is no item.
  private static func isBreak(_ body: Substring) -> Bool {
    let marks = body.filter { !$0.isWhitespace }
    guard let mark = marks.first, "-*_".contains(mark) else { return false }

    return marks.count >= 3 && marks.allSatisfy { $0 == mark }
  }

  /// A list marker's width with its spaces, and the text after it.
  private static func listItem(_ body: Substring) -> (width: Int, text: String)? {
    guard let match = body.firstMatch(of: /^(?:[-*+]|\d{1,9}[.)])(?: +|$)/) else { return nil }

    return (match.output.count, String(body.dropFirst(match.output.count)))
  }
}
