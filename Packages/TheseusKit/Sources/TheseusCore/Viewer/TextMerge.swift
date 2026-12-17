import Foundation

/// Line-based three-way merge, as `diff3` does it: the text with both sides' changes to `base`, or nil when they change the same or
/// adjacent lines differently. Lines compare as exact UTF-8 bytes with their terminators, so CRLF files split into lines and a change
/// between canonically equivalent spellings still counts as a change.
public func mergeText(base: String, ours: String, theirs: String) -> String? {
  let baseLines = byteLines(base)
  let ourHunks = hunks(from: baseLines, to: byteLines(ours))
  let theirHunks = hunks(from: baseLines, to: byteLines(theirs))
  var merged: [UInt8] = []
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

    merged += baseLines[position..<hunk.range.lowerBound].joined()
    merged += hunk.lines.joined()
    position = hunk.range.upperBound
  }

  merged += baseLines[position...].joined()
  return String(decoding: merged, as: UTF8.self)
}

private struct LineHunk: Equatable {
  let range: Range<Int>
  let lines: [[UInt8]]
}

/// The UTF-8 bytes of each line, each ending with its own `\n` or `\r\n`; the last holds whatever follows the final newline.
private func byteLines(_ text: String) -> [[UInt8]] {
  var lines: [[UInt8]] = []
  var line: [UInt8] = []

  for byte in text.utf8 {
    line.append(byte)
    guard byte == 0x0A else { continue }

    lines.append(line)
    line = []
  }

  lines.append(line)
  return lines
}

/// The runs of `base` lines that `lines` replaces, in order.
private func hunks(from base: [[UInt8]], to lines: [[UInt8]]) -> [LineHunk] {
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
