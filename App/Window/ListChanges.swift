import AppKit

/// Rows a list gains or loses fade in or out while the rows around them move, as in Finder and Mail; rows that stay keep their views.
/// A slide left an inserted row view at the top of the table once the animation ended, so the rows only fade. A window nobody can see
/// changes at once: on a session switched out by fast user switching the animations never finished and left rows overlapping.
extension NSTableView {
  fileprivate var rowAnimation: AnimationOptions { window?.occlusionState.contains(.visible) == true ? .effectFade : [] }

  /// Turns rows `old` into `new`, matched by `same`. `update` switches the data source to `new`, once the table has counted `old`;
  /// a table that had not counted its rows yet would count `new` and then add the insertions to it.
  func animateRows<Item>(from old: [Item], to new: [Item], by same: (Item, Item) -> Bool, update: () -> Void) {
    _ = numberOfRows
    update()
    let (removed, inserted) = rowChanges(from: old, to: new, by: same)
    guard !removed.isEmpty || !inserted.isEmpty else { return }

    beginUpdates()
    removeRows(at: removed, withAnimation: rowAnimation)
    insertRows(at: inserted, withAnimation: rowAnimation)
    endUpdates()
  }
}

extension NSOutlineView {
  /// Turns `parent`'s children from `oldChildren` into `newChildren`, then does the same under each child that stays: animated while it
  /// is open, reloaded while it is closed. A nil item is the root. Items match by identity. `update` switches the data source to the new
  /// children, once the outline has counted the old ones.
  func animateChildren(of parent: AnyObject?, oldChildren: (AnyObject?) -> [AnyObject], newChildren: (AnyObject?) -> [AnyObject], update: () -> Void) {
    let old = oldChildren(parent)
    _ = numberOfRows
    update()
    var closed: [AnyObject] = []
    beginUpdates()
    applyChildren(of: parent, from: old, to: newChildren(parent), oldChildren: oldChildren, newChildren: newChildren, closed: &closed)
    endUpdates()

    for item in closed { reloadItem(item, reloadChildren: true) }
  }

  private func applyChildren(of parent: AnyObject?, from old: [AnyObject], to new: [AnyObject], oldChildren: (AnyObject?) -> [AnyObject], newChildren: (AnyObject?) -> [AnyObject], closed: inout [AnyObject]) {
    let (removed, inserted) = rowChanges(from: old, to: new, by: ===)

    if !removed.isEmpty { removeItems(at: removed, inParent: parent, withAnimation: rowAnimation) }

    if !inserted.isEmpty { insertItems(at: inserted, inParent: parent, withAnimation: rowAnimation) }

    let kept = Set(old.map(ObjectIdentifier.init))

    for item in new where kept.contains(ObjectIdentifier(item)) {
      let before = oldChildren(item)
      let after = newChildren(item)
      guard !before.elementsEqual(after, by: ===) else { continue }

      if isItemExpanded(item) {
        applyChildren(of: item, from: before, to: after, oldChildren: oldChildren, newChildren: newChildren, closed: &closed)
      } else {
        closed.append(item)
      }
    }
  }
}

/// The positions to remove from `old` and to insert into `new`. A moved item counts as both.
func rowChanges<Item>(from old: [Item], to new: [Item], by same: (Item, Item) -> Bool) -> (removed: IndexSet, inserted: IndexSet) {
  var removed = IndexSet()
  var inserted = IndexSet()

  for change in new.difference(from: old, by: same) {
    switch change {
    case .remove(let offset, _, _): removed.insert(offset)
    case .insert(let offset, _, _): inserted.insert(offset)
    }
  }

  return (removed, inserted)
}
