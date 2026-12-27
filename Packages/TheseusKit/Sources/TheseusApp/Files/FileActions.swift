import AppKit
import ConversationKit
import FolderKit
import TheseusCore
import TheseusUI

/// The commands on files, shared by the file tree and the Viewer's thumbnails: one context menu, and the work behind it.
/// The context menu acts on the items it was opened on; the menu bar acts on `selection`. Renames, new files and folders, duplicates
/// and trashing undo with `undoStack`. The view showing the files supplies what differs: renaming in place, Quick Look's anchor,
/// where a new file or folder goes, and what to select once an item lands.
@MainActor
final class FileActions: NSObject, NSMenuItemValidation {
  private static let contextItems: [(LocalizedStringResource, Selector)?] = [
    (.changesOpen, #selector(openFiles(_:))),
    (.filesQuickLook, #selector(quickLookFiles(_:))),
    nil,
    (.changesReveal, #selector(revealFiles(_:))),
    (.filesRevealInSidebar, #selector(revealFilesInSidebar(_:))),
    (.changesCopyPath, #selector(copyFilePaths(_:))),
    nil,
    (.filesRename, #selector(renameFile(_:))),
    (.filesDuplicate, #selector(duplicateFiles(_:))),
    (.filesNewFile, #selector(newFile(_:))),
    (.filesNewFolder, #selector(newFolder(_:))),
    nil,
    (.filesMoveToTrash, #selector(moveFilesToTrash(_:)))
  ]

  /// The commands that give away where a file is, left out for one in a project made by name alone.
  private static let pathCommands: Set<Selector> = [#selector(revealFiles(_:)), #selector(copyFilePaths(_:))]

  let undoStack = UndoManager()
  var window: () -> NSWindow? = { nil }
  var selection: () -> [URL] = { [] }
  var open: ([URL]) -> Void = { urls in for url in urls { NSWorkspace.shared.open(url) } }
  var quickLook: ([URL]) -> Void = { _ in }
  /// Selects an item in the Files sidebar; nil leaves Reveal in Sidebar out, as the sidebar's own menu does.
  var revealInSidebar: ((URL) -> Void)?
  /// Whether the Files sidebar lists an item, so it can be revealed there.
  var sidebarHolds: (URL) -> Bool = { _ in false }
  var beginRename: (URL) -> Void = { _ in }
  /// Whether a row's name is being edited, when Command-Delete belongs to the field and the menu bar's Move to Trash is off.
  var isRenaming: () -> Bool = { false }
  /// Folders that stay where they are, so Rename, Duplicate and Move to Trash are off for them.
  var fixed: [URL] = []
  /// The folder a new file or folder goes in, given the items the command acts on.
  var newItemParent: ([URL]) -> URL? = { urls in urls.last?.deletingLastPathComponent() }
  /// An item landed at a URL after a rename, a new file or folder, or an undo. A moved item comes with where it was; a new item has nil
  /// and its name should be edited next.
  var onPlace: (URL, URL?) -> Void = { _, _ in }
  /// The project whose bookmarks the menu's Add Bookmark adds to; nil leaves it out.
  var linkProject: URL?
  /// The project window's session commands, which title Add Bookmark and carry it out.
  weak var linkTarget: AnyObject?
  /// Whether the menu bar's shortcuts reach these commands from the view, so the context menu shows them.
  var showsShortcuts = false

  /// The context menu's items for `urls`, only the commands in `kept` when given, then Add Bookmark.
  func menuItems(for urls: [URL], keeping kept: Set<Selector>? = nil) -> [NSMenuItem] {
    let items = commandItems(for: urls, keeping: kept)
    guard let linkProject, kept == nil || kept?.contains(#selector(SessionCommands.toggleBookmark(_:))) == true else { return items }

    return items + [.separator()] + linkMenuItems(urls.map { .file($0, project: linkProject) }, target: linkTarget)
  }

  private func commandItems(for urls: [URL], keeping kept: Set<Selector>?) -> [NSMenuItem] {
    let entries = Self.contextItems.filter { entry in
      guard let action = entry?.1 else { return true }

      if Self.pathCommands.contains(action), !urls.allSatisfy(canReveal) { return false }

      return kept?.contains(action) != false && (action != #selector(revealFilesInSidebar(_:)) || revealInSidebar != nil)
    }
    // A separator stays only between two groups that both kept a command.
    let groups = entries.split { $0 == nil }.filter { !$0.isEmpty }

    return groups.enumerated().flatMap { index, group in
      let items = group.compactMap(\.self).map { title, action in
        let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

        item.target = self
        item.representedObject = urls

        if showsShortcuts { item.showMenuBarShortcut() }

        return item
      }

      return index == 0 ? items : [.separator()] + items
    }
  }

  /// The items `sender` acts on.
  func targets(_ sender: Any?) -> [URL] { (sender as? NSMenuItem)?.representedObject as? [URL] ?? selection() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    // A context menu's item carries its rows; the menu bar's acts on the selection, which holds the row being renamed.
    if menuItem.action == #selector(moveFilesToTrash(_:)), menuItem.representedObject == nil, isRenaming() { return false }

    if let action = menuItem.action, Self.pathCommands.contains(action), !targets(menuItem).allSatisfy(canReveal) { return false }

    let count = targets(menuItem).count
    let movesFixed = targets(menuItem).contains { url in fixed.contains { $0.path == url.standardizedFileURL.path } }

    switch menuItem.action {
    case #selector(newFile(_:)), #selector(newFolder(_:)): return newItemParent(targets(menuItem)) != nil
    case #selector(renameFile(_:)): return count == 1 && !movesFixed
    case #selector(duplicateFiles(_:)), #selector(moveFilesToTrash(_:)): return count > 0 && !movesFixed
    case #selector(revealFilesInSidebar(_:)): return count == 1 && targets(menuItem).allSatisfy { sidebarHolds($0) && FileManager.default.fileExists(atPath: $0.path) }
    case #selector(openFiles(_:)), #selector(quickLookFiles(_:)), #selector(revealFiles(_:)): return count > 0 && targets(menuItem).allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    default: return count > 0
    }
  }

  @objc func openFiles(_ sender: Any?) { open(targets(sender)) }

  @objc func quickLookFiles(_ sender: Any?) { quickLook(targets(sender)) }

  @objc func revealFiles(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting(targets(sender)) }

  @objc func revealFilesInSidebar(_ sender: Any?) { targets(sender).first.map { revealInSidebar?($0) } }

  @objc func copyFilePaths(_ sender: Any?) { copyToPasteboard(targets(sender).map(\.path).joined(separator: "\n")) }

  @objc func renameFile(_ sender: Any?) { targets(sender).first.map(beginRename) }

  @objc func duplicateFiles(_ sender: Any?) {
    let sources = targets(sender)

    FileOperations.run {
      var copies: [URL] = []
      let outcome = FileOperations.each(sources) { copies.append(try FileOperations.duplicate($0)) }
      return (copies, outcome)
    } completion: { [weak self] result in
      guard let self, case .success(let (copies, outcome)) = result else { return }

      if let failure = outcome.failures.first { showError(failure.error, .duplicate, names: outcome.failures.map(\.url.lastPathComponent)) }

      guard !copies.isEmpty else { return }

      let created = copies.map { ($0, ItemIdentity($0)) }
      undoStack.registerUndo(withTarget: self) { actions in actions.trashCreated(created, action: .filesDuplicate) }
      undoStack.setActionName(String(localized: .filesDuplicate))
    }
  }

  @objc func newFile(_ sender: Any?) {
    guard let parent = newItemParent(targets(sender)) else { return }

    let url = UniqueDestination.url(forFilename: String(localized: .filesUntitledFile), in: parent)

    do {
      try Data().write(to: url, options: .withoutOverwriting)
    } catch {
      return showError(error, title: error.localizedDescription)
    }

    onPlace(url, nil)
    let created = [(url, ItemIdentity(url))]
    undoStack.registerUndo(withTarget: self) { actions in actions.trashCreated(created, action: .filesNewFile) }
    undoStack.setActionName(String(localized: .filesNewFile))
  }

  @objc func newFolder(_ sender: Any?) {
    guard let parent = newItemParent(targets(sender)) else { return }

    let url = UniqueDestination.url(forFilename: String(localized: .filesUntitledFolder), in: parent)

    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    } catch {
      return showError(error, .createFolder, names: [url.lastPathComponent])
    }

    onPlace(url, nil)
    let created = [(url, ItemIdentity(url))]
    undoStack.registerUndo(withTarget: self) { actions in actions.trashCreated(created, action: .filesNewFolder) }
    undoStack.setActionName(String(localized: .filesNewFolder))
  }

  @objc func moveFilesToTrash(_ sender: Any?) { trash(targets(sender), action: .filesMoveToTrash) }

  /// Gives `url` a new name typed in place, checking it first.
  func rename(_ url: URL, to typed: String) {
    let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != url.lastPathComponent else { return }
    guard !name.contains("/"), !name.contains(":"), name != ".", name != ".." else {
      return showError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteInvalidFileNameError), .rename, names: [url.lastPathComponent])
    }

    move(url, to: url.deletingLastPathComponent().appending(path: name), action: .filesRename)
  }

  /// Renames or moves an item back and forth, placing it where it lands. Undo moves it back only while the item at its new path is
  /// still the one moved, as `identity` (when given) checks before this move too.
  private func move(_ source: URL, to destination: URL, action: LocalizedStringResource, identity: ItemIdentity? = nil) {
    if let identity, ItemIdentity(source) != identity {
      let error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: String(localized: .filesUndoReplaced)])
      return showError(error, .rename, names: [source.lastPathComponent])
    }

    do {
      // Unsaved Viewer edits would stay with the old path, where they could no longer be saved.
      try ViewerFileDraft.saveDrafts(under: source)
      try FileManager.default.moveItem(at: source, to: destination)
    } catch {
      return showError(error, .rename, names: [source.lastPathComponent])
    }

    onPlace(destination, source)
    let moved = ItemIdentity(destination)
    undoStack.registerUndo(withTarget: self) { actions in actions.move(destination, to: source, action: action, identity: moved) }
    undoStack.setActionName(String(localized: action))
  }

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

    undoStack.registerUndo(withTarget: self) { actions in actions.putBack(trashed, action: action) }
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

    let created = restored.map { ($0, ItemIdentity($0)) }
    undoStack.registerUndo(withTarget: self) { actions in actions.trashCreated(created, action: action) }
    undoStack.setActionName(String(localized: action))
  }

  /// Trashes items an earlier command made or put back, skipping any path that now holds something else.
  private func trashCreated(_ items: [(url: URL, identity: ItemIdentity?)], action: LocalizedStringResource) {
    let unchanged = items.filter { $0.identity != nil && ItemIdentity($0.url) == $0.identity }.map(\.url)
    let replaced = items.map(\.url).filter { !unchanged.contains($0) }

    if !replaced.isEmpty {
      let error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSLocalizedDescriptionKey: String(localized: .filesUndoReplaced)])
      showError(error, .moveToTrash, names: replaced.map(\.lastPathComponent))
    }

    trash(unchanged, action: action)
  }

  func showError(_ error: any Error, _ action: FileAction, names: [String]) { showError(error, title: action.failureTitle(names: names)) }

  private func showError(_ error: any Error, title: String) {
    let alert = NSAlert(error: error)

    alert.messageText = title
    alert.informativeText = error.localizedDescription

    guard let window = window() else {
      alert.runModal()
      return
    }

    alert.beginSheetModal(for: window)
  }
}

extension FileActions {
  /// The commands on the files `transcript` names, which Quick Look shows over its text.
  convenience init(transcript: TranscriptView) {
    self.init()
    quickLook = { [unowned transcript] urls in transcript.textView.quickLook(urls.map { $0 as NSURL }, at: 0) }
  }

  /// The commands on a file in the menus of a transcript's file links, file rows and sent files.
  func transcriptItems(for url: URL) -> [NSMenuItem] { menuItems(for: [url], keeping: Self.transcriptCommands) }

  private static let transcriptCommands: Set<Selector> = [#selector(openFiles(_:)), #selector(quickLookFiles(_:)), #selector(revealFiles(_:)), #selector(revealFilesInSidebar(_:)), #selector(copyFilePaths(_:))]
}
