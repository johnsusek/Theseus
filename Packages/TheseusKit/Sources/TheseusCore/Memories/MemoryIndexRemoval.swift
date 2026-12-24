import Foundation

/// A memory index (`MEMORY.md`) with every link to one memory file taken out, and what it takes to put them back, so deleting a
/// memory can be undone. A list item that is only the link goes whole; a link inside other text leaves its title as plain text.
public struct MemoryIndexRemoval {
  private struct Edit {
    let offset: Int
    let original: String
    let remaining: String?
    let links: [String]
  }

  /// The index without the links.
  public let text: String
  private let edits: [Edit]
  /// Whether the index had no link to the file.
  public var isEmpty: Bool { edits.isEmpty }

  /// Takes the links to `filename` out of the index `text`.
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

  /// Puts the removed lines back into `current`, the index as it is now, near where they were among the lines that survived. A link
  /// whose line was since edited away is added at the end as a list item.
  public func restoring(in current: String) -> String {
    guard !edits.isEmpty else { return current }

    var lines = Self.lines(in: current)
    let kept = Self.lines(in: text)
    let difference = lines.difference(from: kept)
    var removed = Set<Int>()
    var inserted = Set<Int>()

    for change in difference {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }

    let oldOffsets = kept.indices.filter { !removed.contains($0) }
    let newOffsets = lines.indices.filter { !inserted.contains($0) }
    let surviving = Dictionary(uniqueKeysWithValues: zip(oldOffsets, newOffsets))
    var next = newOffsets.last.map { $0 + 1 } ?? lines.count
    var insertionOffsets = Array(repeating: next, count: kept.count + 1)

    for offset in kept.indices.reversed() {
      if let anchor = surviving[offset] { next = anchor }

      insertionOffsets[offset] = next
    }

    let newline = current.first(where: \.isNewline) ?? edits.lazy.compactMap { $0.original.last }.first(where: \.isNewline) ?? "\n"

    for edit in edits.reversed() {
      if edit.remaining == nil {
        Self.insert(edit.original, at: insertionOffsets[edit.offset], in: &lines, newline: newline)
      } else if let offset = surviving[edit.offset] {
        lines[offset] = edit.original
      } else {
        for link in edit.links {
          Self.insert("- " + link, at: lines.count, in: &lines, newline: newline)
        }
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
