/// Which sidebar lists have their windows open with Single Window Mode off. Hide Sidebar keeps the set, so Show Sidebar opens the same
/// windows again.
struct SidebarOpenLists: Equatable {
  private(set) var kinds: Set<SidebarKind>
  private(set) var isShown: Bool
  /// The lists on screen.
  var shown: Set<SidebarKind> { isShown ? kinds : [] }

  init(kinds: Set<SidebarKind>, isShown: Bool) {
    self.kinds = kinds
    self.isShown = isShown && !kinds.isEmpty
  }

  /// Opens one list. The lists hidden with the sidebar stay closed.
  mutating func open(_ kind: SidebarKind) { self = Self(kinds: shown.union([kind]), isShown: true) }

  mutating func close(_ kind: SidebarKind) { self = Self(kinds: kinds.subtracting([kind]), isShown: isShown) }

  /// Opens the lists that were hidden together, or `kind` when there are none.
  mutating func show(or kind: SidebarKind) { self = Self(kinds: kinds.isEmpty ? [kind] : kinds, isShown: true) }

  mutating func hide() { isShown = false }
}
