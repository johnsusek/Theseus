import Foundation

/// One edit to the transcript's text: the elements at `old` give way to the new elements at `new`.
package struct ElementEdit: Equatable {
  package var old: Range<Int>
  package var new: Range<Int>

  package init(old: Range<Int>, new: Range<Int>) {
    self.old = old
    self.new = new
  }
}

/// The edits that turn `old` into `new`, last first, so applying one leaves the ranges of those before it valid.
/// Equal elements are left alone.
package func elementEdits(from old: [TranscriptElement], to new: [TranscriptElement]) -> [ElementEdit] {
  func same(_ oldIndex: Int, _ newIndex: Int) -> Bool { old[oldIndex] == new[newIndex] }

  let shorter = min(old.count, new.count)
  var prefix = 0
  var suffix = 0

  while prefix < shorter, same(prefix, prefix) { prefix += 1 }

  while suffix < shorter - prefix, same(old.count - 1 - suffix, new.count - 1 - suffix) { suffix += 1 }

  let oldIds = old[prefix..<(old.count - suffix)].map(\.id)
  let newIds = new[prefix..<(new.count - suffix)].map(\.id)
  var removed: Set<Int> = []
  var inserted: Set<Int> = []
  var edits: [ElementEdit] = []
  var oldIndex = 0
  var newIndex = 0
  var isOpen = false

  for change in newIds.difference(from: oldIds) {
    switch change {
    case .remove(let offset, _, _): removed.insert(offset)
    case .insert(let offset, _, _): inserted.insert(offset)
    }
  }

  /// Grows the edit in progress, or starts one where the last unchanged element ended.
  func change(old oldCount: Int, new newCount: Int) {
    if !isOpen { edits.append(ElementEdit(old: (prefix + oldIndex)..<(prefix + oldIndex), new: (prefix + newIndex)..<(prefix + newIndex))) }

    let last = edits.count - 1
    edits[last].old = edits[last].old.lowerBound..<(edits[last].old.upperBound + oldCount)
    edits[last].new = edits[last].new.lowerBound..<(edits[last].new.upperBound + newCount)
    isOpen = true
    oldIndex += oldCount
    newIndex += newCount
  }

  while oldIndex < oldIds.count || newIndex < newIds.count {
    if oldIndex < oldIds.count, removed.contains(oldIndex) {
      change(old: 1, new: 0)
    } else if newIndex < newIds.count, inserted.contains(newIndex) {
      change(old: 0, new: 1)
    } else if same(prefix + oldIndex, prefix + newIndex) {
      isOpen = false
      oldIndex += 1
      newIndex += 1
    } else {
      change(old: 1, new: 1)
    }
  }

  return edits.reversed()
}
