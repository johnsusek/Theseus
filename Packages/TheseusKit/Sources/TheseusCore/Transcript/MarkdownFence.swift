import Foundation

/// Tracks top-level fenced code in a sequence of Markdown lines.
public struct MarkdownFence {
  /// What a line is, read in order: outside a fence, a fence's opening line, inside a fence, or its closing line.
  public enum Line {
    case prose, opening, code, closing
  }

  private var marker: Character?
  private var length = 0

  /// The lines read so far left a fence open.
  public var isOpen: Bool { marker != nil }

  /// Makes a tracker outside any fence.
  public init() {}

  /// Reads the next line and says what it is. A fence opens with three or more backticks or tildes, indented at most three
  /// spaces, and closes with at least as many of the same character and nothing else on the line.
  public mutating func consume(_ line: Substring) -> Line {
    let content: Line = isOpen ? .code : .prose
    let trimmed = line.drop { $0 == " " }
    guard line.distance(from: line.startIndex, to: trimmed.startIndex) <= 3,
          let character = trimmed.first, character == "`" || character == "~" else { return content }

    let run = trimmed.prefix { $0 == character }
    let count = run.count
    guard count >= 3 else { return content }

    let rest = trimmed[run.endIndex...]

    if let marker {
      guard character == marker, count >= length, rest.allSatisfy({ $0 == " " || $0 == "\t" }) else { return .code }

      self.marker = nil
      return .closing
    }

    guard character != "`" || !rest.contains("`") else { return .prose }

    marker = character
    length = count
    return .opening
  }
}

/// A reply's complete fenced code blocks and the end index of each closing fence.
public func fencedBlocks(_ text: String) -> [(code: String, end: String.Index)] {
  var blocks: [(code: String, end: String.Index)] = []
  var fence = MarkdownFence()
  var lines: [Substring] = []
  var start = text.startIndex

  while start < text.endIndex {
    let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
    let line = text[start..<end]

    switch fence.consume(line) {
    case .opening: lines = []
    case .code: lines.append(line)
    case .closing: blocks.append((lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), end))
    case .prose: break
    }

    start = end < text.endIndex ? text.index(after: end) : end
  }

  return blocks
}
