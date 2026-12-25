import Foundation

/// The `key: value` pairs between a Markdown file's opening and closing `---`. Quotes around a value are dropped. A block scalar (`>` or `|`) reads
/// as its indented lines, folded with spaces or kept on their own lines. A list, inline (`[a, b]`) or as dash lines below its key, reads as its items
/// joined with ", ". An argument hint such as `[interval] [prompt]` or `[issue number]`, several bracket groups or one group of words with no
/// comma, stays as written. One level of nested pairs under a key with no value reads as `parent.key`, as the CLI's memories keep
/// `metadata.type`.
public func frontmatter(of text: String) -> [String: String] {
  let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
  guard lines.first == "---" else { return [:] }

  var fields: [String: String] = [:]
  var parent: String?
  var index = 1

  while index < lines.count {
    let line = lines[index]
    index += 1

    if line == "---" { break }

    guard let first = line.first, first != "-", first != "#" else { continue }

    let nested = first.isWhitespace
    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, !nested || parent != nil else { continue }

    let key = parts[0].trimmingCharacters(in: .whitespaces)
    var value = parts[1].trimmingCharacters(in: .whitespaces)
    guard !key.hasPrefix("-"), !key.hasPrefix("#") else { continue }

    let name = nested ? "\(parent ?? "").\(key)" : key
    let indent = line.prefix { $0.isWhitespace }.count
    // The lines below that belong to this key: indented deeper, or dash items at any indent for a list.
    var below: [String] = []

    while index < lines.count, lines[index] != "---" {
      let next = lines[index]
      let trimmed = next.trimmingCharacters(in: .whitespaces)
      let depth = next.prefix { $0.isWhitespace }.count
      guard trimmed.isEmpty || depth > indent || (value.isEmpty && trimmed.hasPrefix("- ")) else { break }

      below.append(next)
      index += 1
    }

    if ["|", ">", "|-", ">-", "|+", ">+"].contains(value) {
      let kept = below.map { $0.trimmingCharacters(in: .whitespaces) }
      value = value.hasPrefix("|") ? kept.joined(separator: "\n").trimmingCharacters(in: .newlines) : kept.split(separator: "").map { $0.joined(separator: " ") }.joined(separator: "\n")
    } else if value.isEmpty, below.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }) {
      value = below.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("- ") }.map { unquote(String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces)) }.joined(separator: ", ")
    } else if value.isEmpty, !nested {
      // A key with no value opens nested pairs; hand its lines back to the loop.
      index -= below.count
      parent = key
      fields[name] = ""
      continue
    } else if value.hasPrefix("["), value.hasSuffix("]"), isInlineList(value.dropFirst().dropLast()) {
      value = value.dropFirst().dropLast().split(separator: ",").map { unquote($0.trimmingCharacters(in: .whitespaces)) }.joined(separator: ", ")
    } else {
      value = unquote(value)
    }

    if !nested { parent = nil }

    fields[name] = value
  }

  return fields
}

private func isInlineList(_ inner: Substring) -> Bool {
  guard !inner.contains(where: { $0 == "[" || $0 == "]" }) else { return false }

  return inner.contains(",") || !inner.contains(where: \.isWhitespace)
}

private func unquote(_ value: String) -> String {
  if value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") { return String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }

  if value.count > 1, value.hasPrefix("'"), value.hasSuffix("'") { return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }

  return value
}
