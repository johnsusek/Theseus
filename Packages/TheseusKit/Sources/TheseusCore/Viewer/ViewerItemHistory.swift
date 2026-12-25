import Foundation

/// Entries a Viewer keeps even after their pages unload: what the user opened, where each tab last was, and what each of the
/// project's conversations showed.
public struct ViewerItemHistory {
  /// The pages and files the user opened, in order.
  public private(set) var opened: [ViewerEntry] = []
  private var places: [String: ViewerEntry] = [:]
  /// What each conversation's transcript showed, by session id, in the order the conversations first reported.
  private var shown: [(session: String, items: [ViewerItem])] = []
  private var keptItems: [ViewerItem] = []
  private var keptNeedsUpdate = true

  public init() {}

  /// Where the item `id` last was, with its title.
  public func place(for id: String) -> ViewerEntry? { places[id] }

  /// Records where the item `id` is now.
  public mutating func setPlace(_ entry: ViewerEntry) { places[entry.id] = entry }

  /// Takes what the conversation of `session` showed now, as ``ViewerItems/shown(in:exists:)`` lists it.
  public mutating func setShown(_ items: [ViewerItem], for session: String) {
    if let index = shown.firstIndex(where: { $0.session == session }) { shown[index].items = items } else { shown.append((session, items)) }

    keptNeedsUpdate = true
  }

  /// Puts `saved` before the entries opened since launch, dropping those `saved` repeats.
  public mutating func restoreOpened(_ saved: [ViewerEntry]) {
    let savedIds = Set(saved.map(\.id))
    opened = saved + opened.filter { !savedIds.contains($0.id) }
    keptNeedsUpdate = true
  }

  /// The items the Viewer keeps, as ``ViewerItems/kept(opened:shown:)`` lists them, built again only after something changed.
  public mutating func kept() -> [ViewerItem] {
    if keptNeedsUpdate {
      keptItems = ViewerItems.kept(opened: opened, shown: shown.map(\.items))
      keptNeedsUpdate = false
    }

    return keptItems
  }

  /// The item `id`, at its place, or else at `pin`, where its tab was pinned.
  public mutating func item(_ id: String, pin: ViewerEntry? = nil) -> ViewerItem? {
    let place = places[id] ?? pin

    guard var item = kept().first(where: { $0.id == id }) else {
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
  public mutating func keep(_ entry: ViewerEntry) -> Bool {
    guard !kept().contains(where: { $0.id == entry.id }) else { return false }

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
