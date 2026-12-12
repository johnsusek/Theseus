import Foundation

/// The positions to remove from `old` and to insert into `new`. A moved item counts as both.
public func rowChanges<Item>(from old: [Item], to new: [Item], by same: (Item, Item) -> Bool) -> (removed: IndexSet, inserted: IndexSet) {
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
