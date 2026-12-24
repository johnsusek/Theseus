import ClaudeWorkspace
import Foundation

/// Entries a conversation keeps even after their pages unload.
public struct ViewerItemHistory {
  /// The pages and files the user opened, in order.
  public private(set) var opened: [ViewerEntry] = []
  private var places: [String: ViewerEntry] = [:]
  private var keptItems: [ViewerItem] = []
  private var keptNeedsUpdate = true

  public init() {}

  /// Where the item `id` last was, with its title.
  public func place(for id: String) -> ViewerEntry? { places[id] }

  /// Records where the item `entry.id` is now.
  public mutating func setPlace(_ entry: ViewerEntry) { places[entry.id] = entry }

  /// Makes the next read build the kept items from the transcript again.
  public mutating func invalidateTranscript() { keptNeedsUpdate = true }

  /// Puts `saved` before the entries opened since launch, dropping those `saved` repeats.
  public mutating func restoreOpened(_ saved: [ViewerEntry]) {
    let savedIds = Set(saved.map(\.id))
    opened = saved + opened.filter { !savedIds.contains($0.id) }
    keptNeedsUpdate = true
  }

  /// The items the conversation keeps, as ``ViewerItems/kept(in:opened:folder:exists:)`` lists them, built again only after the
  /// transcript changed. A nil transcript keeps the last list.
  public mutating func kept(in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> [ViewerItem] {
    if keptNeedsUpdate, let transcript = transcript() {
      keptItems = ViewerItems.kept(in: transcript, opened: opened, folder: folder())
      keptNeedsUpdate = false
    }

    return keptItems
  }

  /// The item `id`, at its place, or else at `pin`, where its tab was pinned.
  public mutating func item(_ id: String, pin: ViewerEntry? = nil, in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> ViewerItem? {
    let place = places[id] ?? pin

    guard var item = kept(in: transcript(), folder: folder()).first(where: { $0.id == id }) else {
      return place.map { ViewerItem(id: id, origin: .browser, address: $0.address, title: $0.title) }
    }

    if let place, !place.address.isEmpty {
      item.address = place.address
      item.title = place.title
    }

    return item
  }

  /// Adds `entry` to what the user opened. False when the item is kept already.
  @discardableResult
  public mutating func keep(_ entry: ViewerEntry, in transcript: @autoclosure () -> Transcript?, folder: @autoclosure () -> URL) -> Bool {
    guard !kept(in: transcript(), folder: folder()).contains(where: { $0.id == entry.id }) else { return false }

    opened.append(entry)
    keptItems.append(ViewerItem(id: entry.id, origin: .opened, address: entry.address, title: entry.title))
    return true
  }

  /// Moves the item `id` to the renamed file's `entry`, as ``ViewerItems/rename(_:to:opened:kept:)`` does.
  public mutating func rename(_ id: String, to entry: ViewerEntry) {
    setPlace(entry)
    ViewerItems.rename(id, to: entry, opened: &opened, kept: &keptItems)
  }

  /// Records `entry` as where its item is, in its place and among what the user opened. False when nothing changed.
  @discardableResult
  public mutating func remember(_ entry: ViewerEntry) -> Bool {
    let index = opened.firstIndex(where: { $0.id == entry.id })
    guard places[entry.id] != entry || index.map({ opened[$0] != entry }) == true else { return false }

    setPlace(entry)

    if let index { opened[index] = entry }

    return true
  }
}
