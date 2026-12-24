import AppKit
import FolderKit

/// The file tree's commands, which `actions` carries out. The menu bar's act on the selection; the context menu's act on the clicked row,
/// or on the whole selection when the clicked row is part of it. Renames, new files and folders, duplicates and trashing undo with the tree's own
/// undo stack.
extension FileSidebar: NSMenuItemValidation {
  /// Hooks `actions` up to the tree: what is selected, opening folders in place, selecting what Quick Look shows, renaming on rows
  /// and whether one is under way, and selecting where an item lands.
  func connectActions() {
    actions.window = { [weak self] in self?.view.window }
    actions.showsShortcuts = true
    actions.selection = { [weak self] in self?.selectedURLs ?? [] }
    actions.open = { [weak self] urls in self?.openItems(urls) }
    actions.quickLook = { [weak self] urls in
      guard let self else { return }

      let rows = urls.compactMap { node(forPath: $0.path) }.map(outline.row(forItem:)).filter { $0 >= 0 }
      outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
      panelControl.show(from: outline)
    }
    actions.beginRename = { [weak self] url in self?.node(forPath: url.path).map { self?.beginRename($0) } }
    actions.isRenaming = { [weak self] in self?.isRenaming == true }
    actions.newItemParent = { [weak self] urls in
      guard let self else { return nil }
      guard let anchor = urls.last.flatMap({ node(forPath: $0.path) }) else { return root }

      return anchor.isFolder ? anchor.url : anchor.url.deletingLastPathComponent()
    }
    actions.onPlace = { [weak self] url, source in
      guard let self else { return }

      let parent = url.deletingLastPathComponent().standardizedFileURL.path
      let renames = source == nil

      if renames, parent != rootPath, let node = node(forPath: parent) { outline.expandItem(node) }

      pendingSelection = (url.standardizedFileURL.path, renames)
    }
  }

  /// Takes a snapshot of the clicked items because a relisting on disk can move rows while the menu is open.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let clicked = outline.clickedRow
    var urls = selectedURLs

    if clicked >= 0, !outline.selectedRowIndexes.contains(clicked) { urls = url(at: clicked).map { [$0] } ?? [] }

    menu.items = actions.menuItems(for: urls)

    if !menu.items.isEmpty { menu.items.append(.separator()) }

    menu.items.append(NSMenuItem(title: String(localized: .menuProjectAddFolder), action: #selector(ProjectWindowController.addFolderToProject(_:)), keyEquivalent: ""))
    guard urls.count == 1, let folder = urls.first.flatMap({ node(forPath: $0.path) }), isAddedFolder(folder) else { return }

    let remove = NSMenuItem(title: String(localized: .filesRemoveFolder), action: #selector(removeFolder(_:)), keyEquivalent: "")
    remove.target = self
    remove.representedObject = folder.url
    menu.items.append(remove)
  }

  /// Whether `url` is a folder outside the project and the folders already added to it.
  func canAdd(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    guard isFolder(url) else { return false }

    return path != rootPath && !folders.contains { $0.path == path } && !holds(url)
  }

  /// Adds each of `urls` that can be added to the project.
  func addFolders(_ urls: [URL]) {
    let added = urls.filter(canAdd)
    guard !added.isEmpty else { return }

    Task {
      do {
        for url in added { try await discovery.add(url) }
      } catch {
        showFolderError(error)
      }
    }
  }

  @objc private func removeFolder(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    Task {
      do {
        try await discovery.remove(url)
      } catch {
        showFolderError(error)
      }
    }
  }

  private func showFolderError(_ error: any Error) {
    guard let window = view.window else {
      NSApp.presentError(error)
      return
    }

    presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
  }

  /// Whether a row's name is being edited, when the field editor should get Cmd-Z and Cmd-Delete instead of the tree.
  private var isRenaming: Bool { ((view.window?.firstResponder as? NSText)?.delegate as? NSView)?.isDescendant(of: outline) == true }

  /// Passes undo and redo on to the field editor during a rename, so they undo typing rather than file changes.
  override func responds(to selector: Selector!) -> Bool {
    if selector == #selector(undo(_:)) || selector == #selector(redo(_:)), MainActor.assumeIsolated({ isRenaming }) { return false }

    return super.responds(to: selector)
  }

  /// The menu bar's file commands go to `actions`, which acts on the selection and validates them.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if actions.responds(to: action) { return actions }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(undo(_:)):
      menuItem.title = actions.undoStack.undoMenuItemTitle
      return actions.undoStack.canUndo
    case #selector(redo(_:)):
      menuItem.title = actions.undoStack.redoMenuItemTitle
      return actions.undoStack.canRedo
    default: return true
    }
  }

  @objc func undo(_ sender: Any?) { actions.undoStack.undo() }

  @objc func redo(_ sender: Any?) { actions.undoStack.redo() }

  /// Opens files in their apps; a lone folder expands or collapses instead.
  func openItems(_ urls: [URL]) {
    if urls.count == 1, let folder = urls.first.flatMap({ node(forPath: $0.path) }), folder.isFolder {
      if outline.isItemExpanded(folder) { outline.collapseItem(folder) } else { outline.expandItem(folder) }
      return
    }

    for url in urls { NSWorkspace.shared.open(url) }
  }

  /// Edits the row's name in place, with the name selected up to its extension.
  func beginRename(_ node: FileNode) {
    let row = outline.row(forItem: node)
    guard row >= 0, let field = (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCell)?.textField else { return }

    outline.scrollRowToVisible(row)
    field.isEditable = true
    guard view.window?.makeFirstResponder(field) == true else { return }

    renaming = node

    let stem = node.isFolder ? node.name : (node.name as NSString).deletingPathExtension
    field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }

    field.isEditable = false
    let name = field.stringValue
    view.window?.makeFirstResponder(outline)
    // The node the rename began on, since a relisting during the edit can move the field to another row.
    guard let renamed = renaming else { return }

    renaming = nil
    field.stringValue = node(at: outline.row(for: field))?.name ?? renamed.name
    actions.rename(renamed.url, to: name)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), let node = node(at: outline.row(for: control)) else { return false }

    renaming = nil
    (control as? NSTextField)?.stringValue = node.name
    view.window?.makeFirstResponder(outline)
    return true
  }

  // MARK: Drag and drop

  /// An added folder stays where it is, so its row does not drag.
  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
    if let node = item as? FileNode { return isAddedFolder(node) ? nil : node.url as NSURL }

    return (item as? BookmarkedFileRow)?.url as NSURL?
  }

  /// Drops land in a folder: on a folder row, or in the folder holding the row or gap under the pointer. Folders from outside the
  /// project dropped between the added folders' rows, or above the first row, are added to the project.
  func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
    if item == nil, index != NSOutlineViewDropOnItemIndex, index <= folderNodes.filter({ outlineView.row(forItem: $0) >= 0 }).count, !addableFolders(info).isEmpty {
      return .link
    }

    var folder = item as? FileNode

    if let node = folder, !node.isFolder { folder = outlineView.parent(forItem: node) as? FileNode }

    outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
    return drops.validateDrop(info, on: folder?.url ?? root)
  }

  func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
    if item == nil, index != NSOutlineViewDropOnItemIndex {
      addFolders(addableFolders(info))
      return true
    }

    return drops.acceptDrop(info, on: (item as? FileNode)?.url ?? root)
  }

  /// The dragged items when every one is a folder that can be added; else none, so a mixed drag lands as files do.
  private func addableFolders(_ info: any NSDraggingInfo) -> [URL] {
    let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []

    return urls.allSatisfy(canAdd) ? urls : []
  }
}
