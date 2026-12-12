/// A window's back and forward list. An entry can appear more than once, as a page does in a browser's history, but never twice in a row.
public struct NavigationHistory<Entry: AnyObject> {
  public private(set) var entries: [Entry] = []
  /// The current entry's position, or -1 when there is none.
  public private(set) var index = -1

  public var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }

  /// Every entry once, in the order first visited.
  public var unique: [Entry] {
    entries.reduce(into: []) { found, entry in
      if !found.contains(where: { $0 === entry }) { found.append(entry) }
    }
  }

  /// Makes `entry` current. Whatever was ahead of the current entry is dropped.
  public mutating func visit(_ entry: Entry) {
    guard entry !== current else { return }

    entries.removeSubrange((index + 1)...)
    entries.append(entry)
    index = entries.count - 1
  }

  /// Positions behind the current entry that `isShown` keeps, nearest first, each entry once and never the current one.
  public func back(_ isShown: (Entry) -> Bool) -> [Int] { positions(Array((0..<max(index, 0)).reversed()), isShown) }

  /// Positions ahead of the current entry that `isShown` keeps, nearest first, each entry once and never the current one.
  public func forward(_ isShown: (Entry) -> Bool) -> [Int] { positions(Array((index + 1)..<max(entries.count, index + 1)), isShown) }

  public mutating func move(to position: Int) {
    guard entries.indices.contains(position) else { return }

    index = position
  }

  /// Takes every occurrence of `entry` out. When it was current, the entry before it becomes current, or none when nothing was before it.
  public mutating func remove(_ entry: Entry) {
    var kept: [Entry] = []
    var position = -1

    for (offset, item) in entries.enumerated() {
      if item !== entry, item !== kept.last { kept.append(item) }

      if offset == index { position = kept.count - 1 }
    }

    entries = kept
    index = position
  }

  private func positions(_ candidates: [Int], _ isShown: (Entry) -> Bool) -> [Int] {
    var seen: [Entry] = current.map { [$0] } ?? []

    return candidates.filter { position in
      let entry = entries[position]

      guard !seen.contains(where: { $0 === entry }) else { return false }

      seen.append(entry)
      return isShown(entry)
    }
  }

  public init() {}
}
