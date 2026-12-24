/// A window's back and forward list of places, such as the rows of a sidebar, each with the row selected there when the window left
/// it. A place can appear more than once but never twice in a row; selecting rows within a place adds nothing.
public struct PlaceHistory<Place: Hashable> {
  /// A place and the row last selected there.
  public struct Entry {
    public let place: Place
    /// The row selected there, which Back and Forward select again.
    public var selection: AnyHashable?
  }

  /// Every entry in the order visited, repeats included.
  public private(set) var entries: [Entry] = []
  /// The current entry's position, or -1 when there is none.
  public private(set) var index = -1

  /// The entry at ``index``, nil when there is none.
  public var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }

  /// Makes `place` current, dropping whatever was ahead. The current place stays as it is.
  public mutating func visit(_ place: Place) {
    guard place != current?.place else { return }

    entries.removeSubrange((index + 1)...)
    entries.append(Entry(place: place, selection: nil))
    index = entries.count - 1
  }

  /// Keeps the row selected in the current place, to select again on coming back.
  public mutating func remember(_ selection: AnyHashable?) {
    guard entries.indices.contains(index) else { return }

    entries[index].selection = selection
  }

  /// Positions behind the current entry, nearest first, each place once and never the current one.
  public var back: [Int] { positions(Array((0..<max(index, 0)).reversed())) }

  /// Positions ahead of the current entry, nearest first, each place once and never the current one.
  public var forward: [Int] { positions(Array((index + 1)..<max(entries.count, index + 1))) }

  /// Makes the entry at `position` current and returns it.
  public mutating func move(to position: Int) -> Entry? {
    guard entries.indices.contains(position) else { return nil }

    index = position
    return entries[position]
  }

  private func positions(_ candidates: [Int]) -> [Int] {
    var seen: Set<Place> = current.map { [$0.place] } ?? []
    return candidates.filter { seen.insert(entries[$0].place).inserted }
  }

  public init() {}
}
