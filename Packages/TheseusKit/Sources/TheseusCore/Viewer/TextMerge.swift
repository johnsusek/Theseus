import Foundation

/// Line-based three-way merge, as `diff3` does it: the text with both sides' changes to `base`, or nil when they change the same or
/// adjacent lines differently.
public func mergeText(base: String, ours: String, theirs: String) -> String? {
  let baseLines = base.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  let ourHunks = hunks(from: baseLines, to: ours)
  let theirHunks = hunks(from: baseLines, to: theirs)
  var merged: [String] = []
  var position = 0
  var ourIndex = 0
  var theirIndex = 0

  while ourIndex < ourHunks.count || theirIndex < theirHunks.count {
    let ourNext = ourIndex < ourHunks.count ? ourHunks[ourIndex] : nil
    let theirNext = theirIndex < theirHunks.count ? theirHunks[theirIndex] : nil
    let hunk: LineHunk

    if let ourNext, let theirNext, ourNext.range.lowerBound <= theirNext.range.upperBound, theirNext.range.lowerBound <= ourNext.range.upperBound {
      guard ourNext == theirNext else { return nil }

      hunk = ourNext
      ourIndex += 1
      theirIndex += 1
    } else if let ourNext, theirNext.map({ ourNext.range.lowerBound < $0.range.lowerBound }) ?? true {
      hunk = ourNext
      ourIndex += 1
    } else {
      hunk = theirNext!
      theirIndex += 1
    }

    merged += baseLines[position..<hunk.range.lowerBound]
    merged += hunk.lines
    position = hunk.range.upperBound
  }

  merged += baseLines[position...]
  return merged.joined(separator: "\n")
}

private struct LineHunk: Equatable {
  let range: Range<Int>
  let lines: [String]
}

/// The runs of `base` lines that `text` replaces, in order.
private func hunks(from base: [String], to text: String) -> [LineHunk] {
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  let difference = lines.difference(from: base)
  var removed = Set<Int>()
  var inserted = Set<Int>()

  for change in difference {
    switch change {
    case .remove(let offset, _, _): removed.insert(offset)
    case .insert(let offset, _, _): inserted.insert(offset)
    }
  }

  var result: [LineHunk] = []
  var baseIndex = 0
  var lineIndex = 0

  while baseIndex < base.count || lineIndex < lines.count {
    let baseStart = baseIndex
    let lineStart = lineIndex

    while baseIndex < base.count, removed.contains(baseIndex) { baseIndex += 1 }

    while lineIndex < lines.count, inserted.contains(lineIndex) { lineIndex += 1 }

    if baseIndex == baseStart, lineIndex == lineStart {
      baseIndex += 1
      lineIndex += 1
      continue
    }

    result.append(LineHunk(range: baseStart..<baseIndex, lines: Array(lines[lineStart..<lineIndex])))
  }

  return result
}
