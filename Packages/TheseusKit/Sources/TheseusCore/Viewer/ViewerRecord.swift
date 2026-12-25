import Foundation

/// What a window's Viewer keeps across launches: its tabs and what it opened, saved under a key for the window's project, and the
/// project's pinned tabs. It reads and writes the tabs in the app's `ViewerStore` and the pins in the project's `ProjectState`.
@MainActor
public final class ViewerRecord {
  /// The start page's tab, saved by its id alone.
  public static let homeId = "home"

  /// What the project's conversations showed and what the user opened, with where each tab last was, saved with the tabs.
  public var history = ViewerItemHistory()
  private let key: String
  private let store: ViewerStore
  private let project: ProjectState

  /// Saves tabs in `store` under `key`, and pins in `project`.
  public init(store: ViewerStore, key: String, project: ProjectState) {
    self.store = store
    self.key = key
    self.project = project
  }

  /// Restores what was opened and where each saved tab was, and returns the saved state to bring the tabs back from.
  public func restore() -> ViewerState? {
    guard let state = store[key] else { return nil }

    history.restoreOpened(state.opened)

    for entry in state.tabs + (state.places ?? []) where entry.id != Self.homeId { history.setPlace(entry) }

    return state
  }

  /// Saves the tabs in order with their selection, and the places of the pins that moved here. Pinned tabs save with the project, and
  /// `entry` gives each other tab's item.
  public func save(tabs: [String], selection: String?, entry: (String) -> ViewerEntry?) {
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

    store[key] = ViewerState(opened: history.opened, tabs: entries, places: places.isEmpty ? nil : places, selection: selection)
  }

  // MARK: Pins

  /// The project's pinned tabs in order, each where it was when pinned. Reading them inside `keepCurrent` follows their changes.
  public var pins: [ViewerEntry] { project.pinnedTabs.compactMap(ViewerEntry.init(tab:)) }

  /// Whether the tab `id` is one of the project's pins.
  public func isPinned(_ id: String) -> Bool { pins.contains { $0.id == id } }

  /// The pinned tab `id`, where it was when pinned.
  public func pin(for id: String) -> ViewerEntry? { pins.first { $0.id == id } }

  /// The pins a conversation shows: a mod pane's only when `hasPane` finds it in the conversation's mod roster.
  public func shownPins(hasPane: (ModAddress) -> Bool) -> [ViewerEntry] {
    pins.filter { entry in
      guard let address = ModAddress(entry.address) else { return true }

      return hasPane(address)
    }
  }

  /// Pins the tab, unless its id does not follow from its address, as for a page with no site.
  public func pin(_ entry: ViewerEntry) {
    guard !isPinned(entry.id), let link = ItemLink.tab(entry, project: URL(filePath: project.path)) else { return }

    project.setPinnedTabs(project.pinnedTabs + [link])
  }

  /// Unpins the tab, which keeps the place it was pinned at unless it has its own, so it can still open once it is no pin.
  public func unpin(_ id: String) {
    if history.place(for: id) == nil, let entry = pin(for: id) { history.setPlace(entry) }

    project.setPinnedTabs(project.pinnedTabs.filter { ViewerEntry(tab: $0)?.id != id })
  }

  /// Puts `entry` in the pin `id`'s place, as a renamed file's pin follows it.
  public func replacePin(_ id: String, with entry: ViewerEntry) {
    var links = project.pinnedTabs
    guard let index = links.firstIndex(where: { ViewerEntry(tab: $0)?.id == id }), let link = ItemLink.tab(entry, project: URL(filePath: project.path)) else { return }

    links[index] = link
    project.setPinnedTabs(links)
  }

  /// Moves the pin `id` to `destination` among `shown`, the pins the conversation shows, keeping the order of the pins it does not.
  /// It moves the stored links, so a link that gives no tab stays as it is.
  public func movePin(_ id: String, to destination: Int, among shown: [ViewerEntry]) {
    var links = project.pinnedTabs
    guard let from = links.firstIndex(where: { ViewerEntry(tab: $0)?.id == id }) else { return }

    let link = links.remove(at: from)
    let visible = shown.filter { $0.id != id }
    let index = min(max(0, destination), visible.count)
    let anchor = index < visible.count ? visible[index].id : visible.last?.id
    let storedIndex = anchor.flatMap { anchor in links.firstIndex { ViewerEntry(tab: $0)?.id == anchor } } ?? 0
    links.insert(link, at: min(storedIndex + (index == visible.count && anchor != nil ? 1 : 0), links.count))
    project.setPinnedTabs(links)
  }
}
