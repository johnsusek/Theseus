import TabKit
import TheseusCore

/// A Viewer's tabs: TabKit's group, plus the start page and the tabs closed most recently. There is at most one start page, it fills a
/// Viewer that has nothing else open, and an item opened while it is selected takes its place.
@MainActor
package struct ViewerTabs {
  package static let homeId = ViewerSession.homeId
  package static let homeItem = TabItem(id: homeId, title: String(localized: .Components.viewerHome), icon: .symbol("square.grid.2x2"))

  package var group = TabGroup()
  /// The ids of the closed tabs, the latest last, for Reopen Closed Tab. Each is listed once, and only the latest `closedLimit` are kept.
  package private(set) var closed: [String] = []
  package static let closedLimit = 50
  /// The tabs that took the start page's place, where Back brings the start page back.
  package private(set) var fromHome: Set<String> = []
  /// The tab Back left for the start page, which Forward opens again.
  package private(set) var homeForward: String?

  package init() { openHome() }

  package var selection: String? { group.selection }
  package var isHomeSelected: Bool { group.selection == Self.homeId }

  package func contains(_ id: String) -> Bool { group.items.contains { $0.id == id } }

  package mutating func openHome() {
    if contains(Self.homeId) { return group.select(Self.homeId) }

    group.open(Self.homeItem)
  }

  package mutating func open(_ item: TabItem, selecting: Bool = true) {
    closed.removeAll { $0 == item.id }

    // The start page gives its place to a tab opened from it, or to the first tab beside the pinned ones.
    let takesHome = isHomeSelected || group.items.filter { !$0.isPinned }.map(\.id) == [Self.homeId]

    guard selecting, takesHome, !contains(item.id), let home = group.items.firstIndex(where: { $0.id == Self.homeId }) else {
      return group.open(item, selecting: selecting)
    }

    group.open(item)
    group.close(Self.homeId)
    group.move(item.id, to: home)
    fromHome.insert(item.id)
    homeForward = nil
  }

  /// Puts the start page back in the place of a tab that took it.
  package mutating func backToHome(from id: String) {
    guard fromHome.contains(id), let index = group.items.firstIndex(where: { $0.id == id }) else { return }

    let hadHome = contains(Self.homeId)

    group.close(id)
    fromHome.remove(id)
    openHome()

    if !hadHome { group.move(Self.homeId, to: min(index, group.items.count - 1)) }

    homeForward = id
  }

  package mutating func close(_ id: String) { apply(.close(id)) }

  /// Closes a tab that has nothing to reopen, such as a blank page's.
  package mutating func discard(_ id: String) { apply(.release(id)) }

  /// Takes the latest closed tab off the list, for the Viewer to open again.
  package mutating func popClosed() -> String? { closed.popLast() }

  /// A page moved to another site: its tab takes the site's id in place, or gives way to the site's tab when there is one.
  package mutating func rename(_ id: String, to item: TabItem) {
    guard let index = group.items.firstIndex(where: { $0.id == id }), id != item.id else { return }

    let wasSelected = group.selection == id
    let selection = group.selection

    if contains(item.id) {
      group.close(id)

      if wasSelected { group.select(item.id) }

      return
    }

    let renamed = TabItem(id: item.id, title: item.title, icon: item.icon, toolTip: item.toolTip, fieldText: item.fieldText, buttons: item.buttons, isPinned: group.items[index].isPinned)

    group.close(id)
    group.insert(renamed, at: index)

    if fromHome.remove(id) != nil { fromHome.insert(item.id) }

    if !wasSelected, let selection { group.select(selection) }
  }

  /// Applies an action from the strip. Tabs it closes go on the closed list, except a discarded one, and the start page comes back
  /// when nothing is left.
  package mutating func apply(_ action: TabAction) {
    let before = group.items.map(\.id)

    group.apply(action)

    if case .release = action {} else {
      let open = Set(group.items.map(\.id))
      let gone = before.filter { $0 != Self.homeId && !open.contains($0) }

      closed = Array((closed.filter { !gone.contains($0) } + gone).suffix(Self.closedLimit))
    }

    if group.items.isEmpty { openHome() }

    fromHome.formIntersection(group.items.map(\.id))

    if !contains(Self.homeId) { homeForward = nil }
  }
}
