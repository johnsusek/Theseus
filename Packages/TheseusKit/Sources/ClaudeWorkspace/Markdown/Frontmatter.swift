import Foundation

/// The single-line `key: value` pairs between a Markdown file's opening and closing `---`. Quotes around a value are dropped. A
/// multi-line value, a block scalar or a list on the lines below its key, reads as empty, and its indented lines are skipped. One
/// level of nested pairs under a key with no value reads as `parent.key`, as the CLI's memories keep `metadata.type`.
public func frontmatter(of text: String) -> [String: String] {
  let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  guard lines.first == "---" else { return [:] }

  var fields: [String: String] = [:]
  var parent: String?

  for line in lines.dropFirst() {
    if line == "---" { break }

    guard let first = line.first, first != "-", first != "#" else { continue }

    let nested = first.isWhitespace
    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, !nested || parent != nil else { continue }

    let key = parts[0].trimmingCharacters(in: .whitespaces)
    var value = parts[1].trimmingCharacters(in: .whitespaces)

    if !nested { parent = value.isEmpty ? key : nil }

    if ["|", ">", "|-", ">-", "|+", ">+"].contains(value) { value = "" }

    if value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"") }

    if value.count > 1, value.hasPrefix("'"), value.hasSuffix("'") { value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'") }

    guard !key.hasPrefix("-"), !key.hasPrefix("#") else { continue }

    fields[nested ? "\(parent ?? "").\(key)" : key] = value
  }

  return fields
}
