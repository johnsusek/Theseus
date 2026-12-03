import AppKit
import FolderKit

/// The file tree's commands. The menu bar's act on the selection; the context menu's act on the clicked row, or on the whole
/// selection when the clicked row is part of it. Renames, new folders, duplicates and trashing undo with the tree's own undo stack.
extension FileSidebar: NSMenuItemValidation {
  private static let contextItems: [(LocalizedStringResource, Selector)?] = [
    (.changesOpen, #selector(openFiles(_:))),
    (.filesQuickLook, #selector(quickLookFiles(_:))),
    nil,
    (.changesReveal, #selector(revealFiles(_:))),
    (.changesCopyPath, #selector(copyFilePaths(_:))),
    nil,
    (.filesRename, #selector(renameFile(_:))),
    (.filesDuplicate, #selector(duplicateFiles(_:))),
    (.filesNewFolder, #selector(newFolder(_:))),
    nil,
    (.filesMoveToTrash, #selector(moveFilesToTrash(_:)))
  ]

  /// Takes a snapshot of the clicked items because a relisting on disk can move rows while the menu is open.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let clicked = outline.clickedRow
    var nodes = selectedNodes

    if clicked >= 0, !outline.selectedRowIndexes.contains(clicked) { nodes = node(at: clicked).map { [$0] } ?? [] }

    menu.items = Self.contextItems.map { entry in
      guard let (title, action) = entry else { return .separator() }

      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = nodes
      return item
    }
  }

  /// The items `sender` acts on.
  private func targets(_ sender: Any?) -> [FileNode] { (sender as? NSMenuItem)?.representedObject as? [FileNode] ?? selectedNodes }

  /// Whether a row's name is being edited, when the field editor should get Cmd-Z and Cmd-Delete instead of the tree.
  private var isRenaming: Bool { ((view.window?.firstResponder as? NSText)?.delegate as? NSView)?.isDescendant(of: outline) == true }

  /// Passes undo and redo on to the field editor during a rename, so they undo typing rather than file changes.
  override func responds(to selector: Selector!) -> Bool {
    if selector == #selector(undo(_:)) || selector == #selector(redo(_:)), MainActor.assumeIsolated({ isRenaming }) { return false }

    return super.responds(to: selector)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let count = targets(menuItem).count

    if isRenaming, menuItem.action == #selector(moveFilesToTrash(_:)) { return false }

    switch menuItem.action {
    case #selector(undo(_:)):
      menuItem.title = undoStack.undoMenuItemTitle
      return undoStack.canUndo
    case #selector(redo(_:)):
      menuItem.title = undoStack.redoMenuItemTitle
      return undoStack.canRedo
    case #selector(newFolder(_:)): return true
    case #selector(renameFile(_:)), #selector(quickLookFiles(_:)): return count == 1
    default: return count > 0
    }
  }

  @objc func undo(_ sender: Any?) { undoStack.undo() }

  @objc func redo(_ sender: Any?) { undoStack.redo() }

  @objc func openFiles(_ sender: Any?) { openItems(targets(sender)) }

  /// Opens files in their apps; a lone folder expands or collapses instead.
  func openItems(_ nodes: [FileNode]) {
    if nodes.count == 1, let folder = nodes.first, folder.isFolder {
      if outline.isItemExpanded(folder) { outline.collapseItem(folder) } else { outline.expandItem(folder) }
      return
    }

    for node in nodes { NSWorkspace.shared.open(node.url) }
  }

  @objc func quickLookFiles(_ sender: Any?) {
    guard let node = targets(sender).first else { return }

    let row = outline.row(forItem: node)
    guard row >= 0 else { return }

    quickLook.show(url: node.url, relativeTo: outline.rect(ofRow: row), of: outline)
  }

  @objc func revealFiles(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting(targets(sender).map(\.url)) }

  @objc func copyFilePaths(_ sender: Any?) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(targets(sender).map(\.path).joined(separator: "\n"), forType: .string)
  }

  @objc func renameFile(_ sender: Any?) {
    guard let node = targets(sender).first else { return }

    beginRename(node)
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
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    view.window?.makeFirstResponder(outline)
    // The node the rename began on, since a relisting during the edit can move the field to another row.
    guard let renamed = renaming else { return }

    renaming = nil
    field.stringValue = node(at: outline.row(for: field))?.name ?? renamed.name
    guard !name.isEmpty, name != renamed.name else { return }
    guard !name.contains("/"), !name.contains(":"), name != ".", name != ".." else {
      return showError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError), .rename, names: [renamed.name])
    }

    move(renamed.url, to: renamed.url.deletingLastPathComponent().appending(path: name), action: .filesRename)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), let node = node(at: outline.row(for: control)) else { return false }

    renaming = nil
    (control as? NSTextField)?.stringValue = node.name
    view.window?.makeFirstResponder(outline)
    return true
  }

  /// Renames or moves an item back and forth, selecting it where it lands.
  private func move(_ source: URL, to destination: URL, action: LocalizedStringResource) {
    do {
      try FileManager.default.moveItem(at: source, to: destination)
    } catch {
      return showError(error, .rename, names: [source.lastPathComponent])
    }

    pendingSelection = (destination.standardizedFileURL.path, false)
    undoStack.registerUndo(withTarget: self) { sidebar in sidebar.move(destination, to: source, action: action) }
    undoStack.setActionName(String(localized: action))
  }

  @objc func duplicateFiles(_ sender: Any?) {
    let sources = targets(sender).map(\.url)

    FileOperations.run {
      var copies: [URL] = []
      let outcome = FileOperations.each(sources) { copies.append(try FileOperations.duplicate($0)) }
      return (copies, outcome)
    } completion: { [weak self] result in
      guard let self, case .success(let (copies, outcome)) = result else { return }

      if let failure = outcome.failures.first { showError(failure.error, .duplicate, names: outcome.failures.map(\.url.lastPathComponent)) }

      guard !copies.isEmpty else { return }

      undoStack.registerUndo(withTarget: self) { sidebar in sidebar.trash(copies, action: .filesDuplicate) }
      undoStack.setActionName(String(localized: .filesDuplicate))
    }
  }

  @objc func newFolder(_ sender: Any?) {
    let anchor = targets(sender).last
    var folder = anchor?.url.deletingLastPathComponent() ?? root

    if let anchor, anchor.isFolder, outline.isItemExpanded(anchor) { folder = anchor.url }

    createFolder(UniqueDestination.url(forFilename: String(localized: .filesUntitledFolder), in: folder), renames: true)
  }

  private func createFolder(_ url: URL, renames: Bool) {
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    } catch {
      return showError(error, .createFolder, names: [url.lastPathComponent])
    }

    let parent = url.deletingLastPathComponent().standardizedFileURL.path

    if parent != rootPath, let node = node(forPath: parent) { outline.expandItem(node) }

    pendingSelection = (url.standardizedFileURL.path, renames)
    undoStack.registerUndo(withTarget: self) { sidebar in sidebar.trash([url], action: .filesNewFolder) }
    undoStack.setActionName(String(localized: .filesNewFolder))
  }

  @objc func moveFilesToTrash(_ sender: Any?) { trash(targets(sender).map(\.url), action: .filesMoveToTrash) }

  /// Moves `urls` to the Trash; undo puts back the ones that went.
  private func trash(_ urls: [URL], action: LocalizedStringResource) {
    var trashed: [(from: URL, to: URL)] = []
    var failed: [(URL, any Error)] = []

    for url in urls {
      do {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)

        if let resulting { trashed.append((url, resulting as URL)) }
      } catch {
        failed.append((url, error))
      }
    }

    FileOperations.didRemove(trashed.map(\.from))

    if let (_, error) = failed.first { showError(error, .moveToTrash, names: failed.map(\.0.lastPathComponent)) }

    guard !trashed.isEmpty else { return }

    undoStack.registerUndo(withTarget: self) { sidebar in sidebar.putBack(trashed, action: action) }
    undoStack.setActionName(String(localized: action))
  }

  private func putBack(_ items: [(from: URL, to: URL)], action: LocalizedStringResource) {
    var restored: [URL] = []

    for item in items {
      do {
        try FileManager.default.moveItem(at: item.to, to: item.from)
        restored.append(item.from)
      } catch {
        showError(error, .move, names: [item.from.lastPathComponent])
      }
    }

    undoStack.registerUndo(withTarget: self) { sidebar in sidebar.trash(restored, action: action) }
    undoStack.setActionName(String(localized: action))
  }

  func showError(_ error: any Error, _ action: FileAction, names: [String]) {
    let alert = NSAlert(error: error)
    alert.messageText = action.failureTitle(names: names)
    alert.informativeText = error.localizedDescription

    guard let window = view.window else {
      alert.runModal()
      return
    }

    alert.beginSheetModal(for: window)
  }

  // MARK: Drag and drop

  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? { (item as? FileNode)?.url as NSURL? }

  /// Drops land in a folder: on a folder row, or in the folder holding the row or gap under the pointer.
  func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
    var folder = item as? FileNode

    if let node = folder, !node.isFolder { folder = outlineView.parent(forItem: node) as? FileNode }

    outlineView.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
    return drops.validateDrop(info, on: folder?.url ?? root)
  }

  func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
    drops.acceptDrop(info, on: (item as? FileNode)?.url ?? root)
  }
}
