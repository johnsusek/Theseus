import AppKit
import Quartz
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The projects column's context menu, a folder's commands from the Files sidebar acting on the clicked project, or on the selected one
/// when the click is on it. New files and folders go inside the project. Renames, new items, duplicates and trashing undo with the
/// column's own undo stack.
extension ProjectsPanel: NSMenuItemValidation {
  func connectActions() {
    actions.window = { [weak self] in self?.view.window }
    actions.selection = { [weak self] in
      guard let self, let row = outline.item(atRow: outline.selectedRow) as? Row else { return [] }

      return [row.entry.path]
    }
    actions.quickLook = { [weak self] urls in
      guard let self else { return }

      panelControl.items = { urls.map { $0 as NSURL } }
      panelControl.show(from: outline)
    }
    panelControl.sourceFrame = { [weak self] item in
      guard let self, let window = outline.window, let row = self.row(for: item.previewItemURL) else { return nil }

      return window.convertToScreen(outline.convert(outline.rect(ofRow: row), to: nil))
    }
    actions.beginRename = { [weak self] url in self?.beginRename(url) }
    actions.newItemParent = { $0.last }
    actions.onPlace = { [weak self] _, _ in self?.foldersChanged() }
    actions.onRemove = { [weak self] _ in self?.foldersChanged() }
  }

  /// Lists projects again after their folders moved, came back or went to the Trash.
  private func foldersChanged() {
    folders = ProjectFolderLookup()
    refresh()
  }

  private func row(for url: URL?) -> Int? {
    guard let path = url?.standardizedFileURL.path else { return nil }

    return (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? Row)?.entry.path.standardizedFileURL.path == path }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    let clicked = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
    let urls = (outline.item(atRow: clicked) as? Row).map { [$0.entry.path] } ?? []
    guard let url = urls.first else { return menu.items = [] }

    let pinned = SidebarSettings.shared.pinnedProjects.contains(url.path)
    let pin = NSMenuItem(title: String(localized: pinned ? .projectUnpin : .projectPin), action: #selector(togglePinned(_:)), keyEquivalent: "")
    let remove = NSMenuItem(title: String(localized: .projectRemove), action: #selector(removeProject(_:)), keyEquivalent: "")

    for item in [pin, remove] {
      item.target = self
      item.representedObject = url
    }

    let kept: Set<Selector> = [#selector(FileActions.openFiles(_:)), #selector(FileActions.quickLookFiles(_:)), #selector(FileActions.revealFiles(_:)), #selector(FileActions.copyFilePaths(_:)), #selector(FileActions.renameFile(_:)), #selector(FileActions.duplicateFiles(_:)), #selector(FileActions.newFile(_:)), #selector(FileActions.newFolder(_:))]
    menu.items = [pin, .separator()] + actions.menuItems(for: urls, keeping: kept) + [.separator(), remove]
  }

  /// The project at `url`, unless a window shows or parks it or one of its sessions is running.
  private func removable(_ url: URL) -> Project? {
    let path = url.standardizedFileURL.path
    guard !app.windows.contains(where: { $0.has(url.standardizedFileURL) }), let project = app.workspace.projects.first(where: { $0.path.standardizedFileURL.path == path }) else { return nil }

    return project.sessions.contains { $0.live?.isRunning == true } ? nil : project
  }

  /// Moves the project's transcripts to the Trash, each with the folder of its subagents and tool results, so it leaves the list.
  @objc private func removeProject(_ sender: NSMenuItem) { (sender.representedObject as? URL).map(remove) }

  private func remove(_ url: URL) {
    guard let project = removable(url) else { return }

    let folder = app.workspace.projectsDirectory.standardizedFileURL.path
    let transcripts = project.sessions.compactMap(\.transcriptFile).filter { $0.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == folder }
    let files = transcripts.flatMap { [$0, $0.deletingPathExtension()] }.filter { FileManager.default.fileExists(atPath: $0.path) }
    var trashed: [(from: URL, to: URL)] = []
    var failed: [(URL, any Error)] = []

    for file in files {
      do {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &resulting)

        if let resulting { trashed.append((file, resulting as URL)) }
      } catch {
        failed.append((file, error))
      }
    }

    let gone = trashed.map { $0.from.standardizedFileURL.path }
    app.workspace.remove(project.sessions.filter { session in
      guard let path = session.transcriptFile?.standardizedFileURL.path else { return false }

      return gone.contains { path == $0 || path.hasPrefix($0 + "/") }
    })

    if let (_, error) = failed.first { actions.showError(error, .moveToTrash, names: failed.map(\.0.lastPathComponent)) }

    guard !trashed.isEmpty else { return }

    actions.undoStack.registerUndo(withTarget: self) { panel in panel.putBack(trashed, project: url) }
    actions.undoStack.setActionName(String(localized: .projectRemove))
  }

  private func putBack(_ items: [(from: URL, to: URL)], project url: URL) {
    for item in items {
      do {
        try FileManager.default.moveItem(at: item.to, to: item.from)
      } catch {
        actions.showError(error, .move, names: [item.from.lastPathComponent])
      }
    }

    Task { try? await app.workspace.reload() }
    actions.undoStack.registerUndo(withTarget: self) { panel in panel.remove(url) }
    actions.undoStack.setActionName(String(localized: .projectRemove))
  }

  @objc private func togglePinned(_ sender: NSMenuItem) {
    guard let path = (sender.representedObject as? URL)?.path else { return }

    let settings = SidebarSettings.shared

    if settings.pinnedProjects.contains(path) { settings.pinnedProjects.removeAll { $0 == path } } else { settings.pinnedProjects.append(path) }
  }

  private func beginRename(_ url: URL) {
    guard let row = row(for: url), let field = (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField else { return }

    outline.scrollRowToVisible(row)
    field.isEditable = true
    guard view.window?.makeFirstResponder(field) == true else { return }

    renaming = url
    field.currentEditor()?.selectAll(nil)
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }

    field.isEditable = false
    view.window?.makeFirstResponder(outline)
    guard let renamed = renaming else { return }

    renaming = nil
    let name = field.stringValue
    field.stringValue = renamed.lastPathComponent
    actions.rename(renamed, to: name)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), let renamed = renaming else { return false }

    renaming = nil
    (control as? NSTextField)?.stringValue = renamed.lastPathComponent
    view.window?.makeFirstResponder(outline)
    return true
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(removeProject(_:)): return (menuItem.representedObject as? URL).flatMap(removable) != nil
    case #selector(undo(_:)):
      menuItem.title = actions.undoStack.undoMenuItemTitle
      return actions.undoStack.canUndo
    case #selector(redo(_:)):
      menuItem.title = actions.undoStack.redoMenuItemTitle
      return actions.undoStack.canRedo
    default: return validateSortItem(menuItem)
    }
  }

  @objc func undo(_ sender: Any?) {
    actions.undoStack.undo()
    foldersChanged()
  }

  @objc func redo(_ sender: Any?) {
    actions.undoStack.redo()
    foldersChanged()
  }

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.end(panel) } }
}
