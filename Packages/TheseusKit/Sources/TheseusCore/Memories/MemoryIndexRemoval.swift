import Foundation

public struct MemoryIndexRemoval {
  private struct Edit {
    let offset: Int
    let original: String
    let remaining: String?
    let links: [String]
  }

  public let text: String
  private let edits: [Edit]
  public var isEmpty: Bool { edits.isEmpty }

  public init(removing filename: String, from text: String) {
    let link = /\[([^\[\]]*)\]\(([^)]*)\)/
    var edits: [Edit] = []
    var kept: [String] = []

    for line in Self.lines(in: text) {
      let links = line.matches(of: link)
      let removed = links.filter { $0.output.2 == filename }
      guard let first = removed.first else {
        kept.append(line)
        continue
      }

      let marker = line[..<first.range.lowerBound].trimmingCharacters(in: .whitespaces)
      if removed.count == 1, links.count == 1, ["-", "*", "+"].contains(marker) {
        edits.append(Edit(offset: kept.count, original: line, remaining: nil, links: []))
        continue
      }

      var remaining = ""
      var start = line.startIndex

      for match in removed {
        remaining += line[start..<match.range.lowerBound]
        remaining += match.output.1
        start = match.range.upperBound
      }

      remaining += line[start...]
      edits.append(Edit(offset: kept.count, original: line, remaining: remaining, links: removed.map { String($0.output.0) }))
      kept.append(remaining)
    }

    self.text = kept.joined()
    self.edits = edits
  }

  public func restoring(in current: String) -> String {
    var lines = Self.lines(in: current)
    let newline = current.first(where: \.isNewline) ?? edits.lazy.compactMap { $0.original.last }.first(where: \.isNewline) ?? "\n"

    for edit in edits.reversed() {
      if let remaining = edit.remaining {
        if lines.indices.contains(edit.offset), lines[edit.offset] == remaining {
          lines[edit.offset] = edit.original
        } else if let found = lines.firstIndex(of: remaining), !lines[(found + 1)...].contains(remaining) {
          lines[found] = edit.original
        } else {
          for link in edit.links where !lines.contains(where: { $0.contains(link) }) {
            Self.insert("- " + link, at: lines.count, in: &lines, newline: newline)
          }
        }
      } else if !lines.contains(edit.original) {
        Self.insert(edit.original, at: min(edit.offset, lines.count), in: &lines, newline: newline)
      }
    }

    return lines.joined()
  }

  private static func lines(in text: String) -> [String] {
    guard !text.isEmpty else { return [] }

    return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).compactMap { line in
      if line.endIndex < text.endIndex { return String(line) + String(text[line.endIndex]) }

      return line.isEmpty ? nil : String(line)
    }
  }

  private static func insert(_ line: String, at offset: Int, in lines: inout [String], newline: Character) {
    if offset > 0, lines[offset - 1].last?.isNewline != true { lines[offset - 1].append(newline) }

    lines.insert(offset < lines.count && line.last?.isNewline != true ? line + String(newline) : line, at: offset)
  }
}
