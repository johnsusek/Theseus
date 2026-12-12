import AppKit

@MainActor
func projectListScrollView(_ table: NSTableView, owner: any NSTableViewDataSource & NSTableViewDelegate) -> NSScrollView {
  let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
  column.resizingMask = .autoresizingMask
  table.addTableColumn(column)
  table.headerView = nil
  table.style = .sourceList
  table.rowSizeStyle = .default
  table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
  table.dataSource = owner
  table.delegate = owner
  table.setAccessibilityLabel(String(localized: .projectsTitle))

  let scroll = NSScrollView()
  scroll.documentView = table
  scroll.drawsBackground = false
  scroll.hasVerticalScroller = true
  scroll.autohidesScrollers = true
  return scroll
}

struct ProjectFolderLookup {
  private var folders: [String: Bool] = [:]

  mutating func exists(_ folder: URL) -> Bool {
    let path = folder.path

    if let known = folders[path] { return known }

    let exists = FileManager.default.fileExists(atPath: path)
    folders[path] = exists
    return exists
  }
}
