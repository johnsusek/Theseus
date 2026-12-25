import Foundation

/// The reads of the insights report's markup the Coach needs: an element's inner markup by tag and class, and markup as text.
/// Foundation's tidy parser joins the lines of the report's code blocks, so the report is scanned as text, which keeps them.
enum ReportMarkup {
  /// The inner markup of each `tag` element in `markup` with `className` among its classes, or of every `tag` element for nil, in
  /// the order they open. An element inside a match is not matched again, and one that never closes gives nothing.
  static func elements(_ tag: String, class className: String? = nil, in markup: Substring) -> [Substring] {
    let opening = className.map { "<\(tag)\\b[^>]*\\bclass=\"([^\"]*\\s)?\($0)(\\s[^\"]*)?\"[^>]*>" } ?? "<\(tag)\\b[^>]*>"
    let edge = "</?\(tag)\\b[^>]*>"
    var found: [Substring] = []
    var cursor = markup.startIndex

    while let open = markup.range(of: opening, options: .regularExpression, range: cursor..<markup.endIndex) {
      var depth = 1
      cursor = open.upperBound

      while depth > 0, let next = markup.range(of: edge, options: .regularExpression, range: cursor..<markup.endIndex) {
        depth += markup[next].hasPrefix("</") ? -1 : 1
        cursor = next.upperBound

        if depth == 0 { found.append(markup[open.upperBound..<next.lowerBound]) }
      }
    }

    return found
  }

  /// The text of the first `tag` element of class `className` in `markup`, empty when it has none.
  static func firstText(_ tag: String, class className: String, in markup: Substring) -> String {
    elements(tag, class: className, in: markup).first.map { text($0) } ?? ""
  }

  /// `markup` as text: its tags dropped, its entities decoded and the white space around it trimmed. Line breaks inside stay.
  static func text(_ markup: Substring) -> String {
    decode(markup.replacing(#/<[^>]+>/#, with: "")).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The decoded value of the first `name` attribute in `markup`.
  static func attribute(_ name: String, in markup: Substring) -> String? {
    guard let found = markup.range(of: "\\b\(name)=\"[^\"]*\"", options: .regularExpression) else { return nil }

    return decode(markup[found].dropFirst(name.count + 2).dropLast())
  }

  /// `text` with its named and numeric entities as the characters they stand for. An entity it does not know stays as written.
  static func decode(_ text: some StringProtocol) -> String {
    let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]

    return String(text).replacing(#/&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);/#) { match in
      let name = match.1
      guard name.hasPrefix("#") else { return named[String(name)] ?? String(match.0) }

      let code = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst(), radix: 10)
      return code.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) } ?? String(match.0)
    }
  }
}
