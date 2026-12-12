import AppKit
import Testing
import TheseusCore
@testable import TheseusUI

/// A folder tree over plain objects, so the outline sees the same item across changes.
@MainActor
private final class Tree: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
  final class Node {
    let name: String
    init(_ name: String) { self.name = name }
  }

  var roots: [Node] = []
  var children: [ObjectIdentifier: [Node]] = [:]

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { kids(item).count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { kids(item)[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !kids(item).isEmpty }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? { NSTextField(labelWithString: (item as? Node)?.name ?? "") }

  private func kids(_ item: Any?) -> [Node] { (item as? Node).map { children[ObjectIdentifier($0)] ?? [] } ?? roots }
}

@MainActor
struct ListChangesTests {
  /// A table that has never counted its rows counts the old ones before the model changes, so the insertions are not added twice.
  @Test func uncountedTableTakesChangesOnce() {
    final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      var names = ["a", "b"]
      func numberOfRows(in tableView: NSTableView) -> Int { names.count }
      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { NSTextField(labelWithString: names[row]) }
    }

    let rows = Rows()
    let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
    table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
    table.dataSource = rows
    table.delegate = rows
    table.animateRows(from: rows.names, to: ["a", "b", "c"], by: ==) { rows.names = ["a", "b", "c"] }

    #expect(table.numberOfRows == 3)
  }

  /// Removing the old positions, then inserting the new items at theirs, rebuilds the new list.
  @Test func positionsRebuildTheNewList() {
    let old = ["a", "b", "c", "e"]
    let new = ["c", "a", "d", "e"]
    let (removed, inserted) = rowChanges(from: old, to: new, by: ==)
    var rows = old.indices.filter { !removed.contains($0) }.map { old[$0] }

    for index in inserted { rows.insert(new[index], at: index) }

    #expect(rows == new)
  }

  @Test func outlineRowsFollowRemovalAndInsertionInOpenFolder() {
    let tree = Tree()
    let outline = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.dataSource = tree
    outline.delegate = tree
    // On screen but out of sight, so the animations run.
    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = outline
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    let data = Tree.Node("data")
    let files = ["added", "dough", "notes"].map(Tree.Node.init)
    tree.roots = [data, Tree.Node("recipes")]
    tree.children[ObjectIdentifier(data)] = files
    outline.reloadData()
    outline.expandItem(data)
    #expect(outline.numberOfRows == 5)

    let new = Array(files.dropFirst()) + [Tree.Node("swatch")]
    let children = { (item: AnyObject?) -> [AnyObject] in (item as? Tree.Node).map { tree.children[ObjectIdentifier($0)] ?? [] } ?? tree.roots }
    outline.animateChildren(of: data, oldChildren: children, newChildren: children) { tree.children[ObjectIdentifier(data)] = new }

    RunLoop.main.run(until: .now + 1)

    let names = (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? Tree.Node)?.name }
    #expect(names == ["data", "dough", "notes", "swatch", "recipes"])

    for row in 0..<outline.numberOfRows {
      let view = outline.rowView(atRow: row, makeIfNecessary: false)
      #expect(view?.frame == outline.rect(ofRow: row))
      #expect(view?.alphaValue == 1)
    }
  }
}
