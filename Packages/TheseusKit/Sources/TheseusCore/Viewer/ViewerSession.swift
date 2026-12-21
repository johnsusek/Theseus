import Foundation

/// What a conversation's Viewer keeps across launches: its session's tabs and what it opened, saved under the session's id, and the
/// project's pinned tabs it shares with every Viewer of the project. It reads and writes them in the app's `ViewerStore`.
@MainActor
public final class ViewerSession {
  /// The start page's tab, saved by its id alone.
  public static let homeId = "home"

  /// What the conversation showed and opened, with where each tab last was, saved with its tabs.
  public var history = ViewerItemHistory()
  /// The session whose tabs it saves, nil until the conversation has one.
  public private(set) var id: String?
  private let store: ViewerStore
  private let project: URL

  public init(store: ViewerStore, project: URL) {
    self.store = store
    self.project = project
  }

  // MARK: Saved tabs

  /// Takes the session `id` in place of the one before, whose saved state goes, and restores what it opened. It returns the saved
  /// tabs to bring back, with their places restored, while `unpinned`, the Viewer's unpinned tabs, holds nothing or only the start
  /// page. What was opened before the session had an id, or under a session that started over, comes along.
  public func adopt(_ id: String, unpinned: [String]) -> ViewerState? {
    let state = store[id]

    if let current = self.id { store[current] = nil }

    self.id = id
    history.restoreOpened(state?.opened ?? [])
    guard let state, !state.tabs.isEmpty || state.places != nil || state.selection != nil, [[], [Self.homeId]].contains(unpinned) else { return nil }

    for entry in state.tabs + (state.places ?? []) where entry.id != Self.homeId { history.setPlace(entry) }

    return state
  }

  /// Saves the tabs in order with their selection, and the places of the project's pins that moved here. Pinned tabs save with the
  /// project, and `entry` gives each other tab's item.
  public func save(tabs: [String], selection: String?, entry: (String) -> ViewerEntry?) {
    guard let id else { return }

    let pins = self.pins
    let entries = tabs.compactMap { tab -> ViewerEntry? in
      if tab == Self.homeId { return ViewerEntry(id: tab, address: "") }

      guard !pins.contains(where: { $0.id == tab }), let entry = entry(tab), !entry.address.isEmpty else { return nil }

      return entry
    }
    let places = pins.compactMap { pin -> ViewerEntry? in
      guard let place = history.place(for: pin.id), !place.address.isEmpty, place != pin else { return nil }

      return place
    }

    store[id] = ViewerState(opened: history.opened, tabs: entries, places: places.isEmpty ? nil : places, selection: selection)
  }

  /// Drops the saved state of a conversation discarded before it sent anything, under its session and `other`, one it started since.
  public func forget(also other: String?) {
    if let id { store[id] = nil }

    if let other, other != id { store[other] = nil }
  }

  /// The tabs saved for `sessions`, in their order, leaving out start pages, blank pages and the ids in `open`. Reading
  /// `tabsRevision` follows their changes.
  public func tabs(of sessions: [String], except open: Set<String>) -> [ViewerEntry] {
    var seen = open

    return sessions.flatMap { store[$0]?.tabs ?? [] }.filter { $0.id != Self.homeId && !$0.address.isEmpty && seen.insert($0.id).inserted }
  }

  public var tabsRevision: Int { store.tabsRevision }

  // MARK: Pins

  /// The project's pinned tabs in order, each where it was when pinned. Reading them inside `keepCurrent` follows their changes.
  public var pins: [ViewerEntry] { store.pinned(in: project) }

  public func isPinned(_ id: String) -> Bool { pins.contains { $0.id == id } }

  /// The pins a conversation shows: a mod pane's only when `hasPane` finds it in the conversation's mod roster.
  public func shownPins(hasPane: (ModAddress) -> Bool) -> [ViewerEntry] {
    pins.filter { entry in
      guard let address = ModAddress(entry.address) else { return true }

      return hasPane(address)
    }
  }

  public func pin(_ entry: ViewerEntry) { store.pin(entry, in: project) }

  public func unpin(_ id: String) { store.unpin(id, in: project) }

  /// Puts `entry` in the pin `id`'s place, as a renamed file's pin follows it.
  public func replacePin(_ id: String, with entry: ViewerEntry) { store.replacePin(id, with: entry, in: project) }

  /// Moves the pin `id` to `destination` among `shown`, the pins the conversation shows, keeping the order of the pins it does not.
  public func movePin(_ id: String, to destination: Int, among shown: [ViewerEntry]) {
    let all = pins.filter { $0.id != id }
    let visible = shown.filter { $0.id != id }
    let index = min(max(0, destination), visible.count)
    let anchor = index < visible.count ? visible[index].id : visible.last?.id
    let storedIndex = anchor.flatMap { anchor in all.firstIndex { $0.id == anchor } } ?? 0

    store.movePin(id, to: storedIndex + (index == visible.count && anchor != nil ? 1 : 0), in: project)
  }

  /// Lines a Viewer's pinned tabs up with `shown`, the project's pins it shows. It returns the pinned tabs that are no longer pins,
  /// which the Viewer closes or, holding unsaved edits, unpins, and gives each pin with no tab in `open` the place it was pinned at
  /// unless it has one, for the Viewer to open its tab pinned at its index in `shown`.
  public func syncPins(pinnedTabs: [String], open: [String], shown: [ViewerEntry]) -> [String] {
    let ids = shown.map(\.id)

    for entry in shown where !open.contains(entry.id) && history.place(for: entry.id) == nil { history.setPlace(entry) }

    return pinnedTabs.filter { !ids.contains($0) }
  }
}
