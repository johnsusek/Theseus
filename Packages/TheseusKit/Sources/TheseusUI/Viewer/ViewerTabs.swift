import TabKit
import TheseusCore

/// A Viewer's tabs: the open tabs that are not pins, the selection, the start page and the tabs closed most recently. The project's
/// pins come in from outside, and `group(pinned:tab:)` makes the strip's group from both. There is at most one start page, it fills a
/// Viewer that has nothing else open, and an item opened while it is selected takes its place.
@MainActor
package struct ViewerTabs {
  package static let homeId = ViewerSession.homeId
  package static let homeItem = TabItem(id: homeId, title: String(localized: .Components.viewerHome), icon: .symbol("square.grid.2x2"))

  /// The open tabs that are not pins, in order, the start page among them while it is open.
  package private(set) var ids: [String] = []
  /// The selected tab, which can be a pin.
  package private(set) var selection: String?
  /// The tabs with activity the user hasn't seen. Selecting a tab clears its mark.
  package private(set) var activity: Set<String> = []
  /// The ids of the closed tabs, the latest last, for Reopen Closed Tab. Each is listed once, and only the latest `closedLimit` are kept.
  package private(set) var closed: [String] = []
  package static let closedLimit = 50
  /// The tabs that took the start page's place, where Back brings the start page back.
  package private(set) var fromHome: Set<String> = []
  /// The tab Back left for the start page, which Forward opens again.
  package private(set) var homeForward: String?
  /// The temporary tab a file selected in the sidebar opens, which the next one replaces until it is opened to stay.
  package private(set) var preview: String?

  package init() { openHome() }

  package var isHomeSelected: Bool { selection == Self.homeId }

  /// The strip's tabs: `pinned` first, then the open tabs that are not among them, each made by `tab`, with the selection and the
  /// activity marks.
  package func group(pinned: [String], tab: (_ id: String, _ isPinned: Bool) -> TabItem) -> TabGroup {
    var group = TabGroup()

    for id in pinned { group.open(tab(id, true), selecting: false) }

    for id in ids where !pinned.contains(id) {
      var item = tab(id, false)
      item.isPreview = id == preview
      group.open(item, selecting: false)
    }

    if let selection { group.select(selection) } else { group.deselect() }

    for id in activity { group.setActivity(true, for: id) }

    return group
  }

  package mutating func openHome() {
    if ids.contains(Self.homeId) { return select(Self.homeId) }

    ids.append(Self.homeId)
    select(Self.homeId)
  }

  package mutating func select(_ id: String) {
    selection = id
    activity.remove(id)
  }

  package mutating func markActivity(_ id: String) { activity.insert(id) }

  /// Opens `id` as the preview tab, in the old preview's place, or selects it where it is when it has a tab already.
  package mutating func openPreview(_ id: String, pinned: [String]) {
    guard !ids.contains(id), !pinned.contains(id) else { return select(id) }
    guard let old = preview, let index = ids.firstIndex(of: old) else {
      open(id, pinned: pinned)
      preview = id
      return
    }

    closed.removeAll { $0 == id }
    ids[index] = id
    preview = id
    activity.remove(old)

    if fromHome.remove(old) != nil { fromHome.insert(id) }

    select(id)
  }

  /// Makes the preview tab stay.
  package mutating func keep(_ id: String) {
    if preview == id { preview = nil }
  }

  /// Opens the tab `id` after the others, or selects it where it is, to stay.
  package mutating func open(_ id: String, selecting: Bool = true, pinned: [String]) {
    keep(id)
    closed.removeAll { $0 == id }

    let isOpen = ids.contains(id) || pinned.contains(id)
    // The start page gives its place to a tab opened from it, or to the first tab beside the pinned ones.
    let takesHome = isHomeSelected || ids == [Self.homeId]

    guard selecting, takesHome, !isOpen, let home = ids.firstIndex(of: Self.homeId) else {
      if !isOpen { ids.append(id) }

      if selecting || selection == nil { select(id) }

      return
    }

    ids[home] = id
    select(id)
    fromHome.insert(id)
    homeForward = nil
  }

  /// Puts the start page back in the place of a tab that took it.
  package mutating func backToHome(from id: String, pinned: [String]) {
    guard fromHome.contains(id), let index = ids.firstIndex(of: id) else { return }

    let hadHome = ids.contains(Self.homeId)

    edit(pinned: pinned) { $0.close(id) }
    fromHome.remove(id)
    openHome()

    if !hadHome {
      ids.removeAll { $0 == Self.homeId }
      ids.insert(Self.homeId, at: min(index, ids.count))
    }

    homeForward = id
  }

  package mutating func close(_ id: String, pinned: [String]) { apply(.close(id), pinned: pinned) }

  /// Closes a tab that has nothing to reopen, such as a blank page's.
  package mutating func discard(_ id: String, pinned: [String]) { apply(.release(id), pinned: pinned) }

  /// Takes the latest closed tab off the list, for the Viewer to open again.
  package mutating func popClosed() -> String? { closed.popLast() }

  /// Selects the tab `offset` places along, around the ends.
  package mutating func cycle(_ offset: Int, pinned: [String]) { edit(pinned: pinned) { $0.cycle(offset) } }

  /// A page moved to another site: its tab takes the site's id in place, or gives way to the site's tab when there is one. A pin's
  /// tab is the project's to rename, so only the selection follows it.
  package mutating func rename(_ id: String, to new: String, pinned: [String]) {
    guard id != new else { return }

    let wasSelected = selection == id

    guard let index = ids.firstIndex(of: id) else {
      if wasSelected { select(new) }

      return
    }

    guard !ids.contains(new) && !pinned.contains(new) else {
      edit(pinned: pinned) { $0.close(id) }

      if wasSelected { select(new) }

      return
    }

    ids[index] = new

    if wasSelected { selection = new }

    if activity.remove(id) != nil { activity.insert(new) }

    if fromHome.remove(id) != nil { fromHome.insert(new) }

    if preview == id { preview = new }
  }

  /// Puts back a conversation's saved tabs and selection, the selection falling back to the first tab. With no tab and no pin, the
  /// start page shows.
  package mutating func restore(_ saved: [String], selection chosen: String?, pinned: [String]) {
    ids = saved.filter { !pinned.contains($0) }
    selection = chosen.flatMap { (pinned + ids).contains($0) ? $0 : nil } ?? ids.first ?? pinned.first
    activity.removeAll()
    fromHome.formIntersection(ids)
    preview = nil

    if ids.isEmpty && pinned.isEmpty { openHome() }
  }

  /// Takes in a change of the pins from `old` to `new`. A tab that is no longer a pin closes unless `keeping` holds it, which stays
  /// open first among the other tabs, and a tab that became a pin leaves them.
  package mutating func repin(from old: [String], to new: [String], keeping: [String]) {
    let leaving = old.filter { !new.contains($0) }
    let kept = leaving.filter(keeping.contains)

    ids = kept + ids.filter { !kept.contains($0) }
    edit(pinned: old.filter { !kept.contains($0) } + new.filter { !old.contains($0) }) { group in
      for id in leaving where !kept.contains(id) { group.close(id) }
    }

    if ids.isEmpty && new.isEmpty { openHome() }
  }

  /// Applies an action from the strip, other than a pin's toggle, which is the project's. Tabs it closes go on the closed list,
  /// except a discarded one, and the start page comes back when nothing is left.
  package mutating func apply(_ action: TabAction, pinned: [String]) {
    let before = pinned + ids
    let open = edit(pinned: pinned) { $0.apply(action) }

    if case .release = action {} else {
      let gone = before.filter { $0 != Self.homeId && !open.contains($0) }

      closed = Array((closed.filter { !gone.contains($0) } + gone).suffix(Self.closedLimit))
    }

    if open.isEmpty { openHome() }

    if !ids.contains(Self.homeId) { homeForward = nil }
  }

  /// Runs `change` on the strip's tabs as TabKit's group, so its rules decide which tab is selected, and keeps the open tabs that
  /// are not pins and the selection it leaves. It returns every tab still open.
  @discardableResult
  private mutating func edit(pinned: [String], _ change: (inout TabGroup) -> Void) -> [String] {
    var group = group(pinned: pinned) { id, isPinned in TabItem(id: id, title: "", isPinned: isPinned) }
    let previous = selection

    change(&group)

    let open = group.items.map(\.id)
    ids = group.items.filter { !$0.isPinned }.map(\.id)
    selection = group.selection

    if let preview, !ids.contains(preview) { self.preview = nil }

    activity.formIntersection(open)
    fromHome.formIntersection(open)

    if selection != previous, let selection { activity.remove(selection) }

    return open
  }
}
