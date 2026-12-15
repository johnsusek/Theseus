import Foundation

/// The single-line `key: value` pairs between a Markdown file's opening and closing `---`. Quotes around a value are dropped. A
/// multi-line value, a block scalar or a list on the lines below its key, reads as empty, and its indented lines are skipped.
public func frontmatter(of text: String) -> [String: String] {
  let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  guard lines.first == "---" else { return [:] }

  var fields: [String: String] = [:]

  for line in lines.dropFirst() {
    if line == "---" { break }

    guard let first = line.first, !first.isWhitespace, first != "-", first != "#" else { continue }

    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { continue }

    var value = parts[1].trimmingCharacters(in: .whitespaces)

    if ["|", ">", "|-", ">-", "|+", ">+"].contains(value) { value = "" }

    if value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }

    if value.count > 1, value.hasPrefix("'"), value.hasSuffix("'") { value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }

    fields[parts[0].trimmingCharacters(in: .whitespaces)] = value
  }

  return fields
}
