import AppKit

/// The jump bar across the top of the Viewer while it shows a file: the project, then each folder down to the file. Each menu lists
/// the folder its segment sits in, with folders as submenus.
final class FileJumpBar: JumpBar, NSMenuDelegate {
  /// Opens a file picked from a menu.
  var onPick: (URL) -> Void = { _ in }

  /// Shows the path from `root` to `file`, or hides the bar for nil or a file outside `root`.
  func show(file: URL?, root: URL) {
    let rootPath = root.standardizedFileURL.path
    guard let file, file.standardizedFileURL.path.hasPrefix(rootPath + "/") else { return setHidden(true) }

    var urls = [root]

    for name in file.standardizedFileURL.path.dropFirst(rootPath.count + 1).split(separator: "/") { urls.append(urls[urls.count - 1].appending(path: String(name))) }

    show(urls.enumerated().map { index, url in
      let item = NSMenuItem(title: url.lastPathComponent, action: nil, keyEquivalent: "")
      item.image = index == 0 ? folderIcon(root) : NSWorkspace.shared.icon(forFile: url.path)
      return item
    })
    fill = { [unowned self] index in
      let items = index == 0 ? [rootItem(root)] : items(in: urls[index - 1])
      return (items, items.first { ($0.representedObject as? URL)?.standardizedFileURL == urls[index].standardizedFileURL })
    }
    setHidden(false)
  }

  private func setHidden(_ hidden: Bool) {
    if isHidden != hidden { isHidden = hidden }
  }

  /// The project segment's menu: the project folder, whose submenu lists its top level.
  private func rootItem(_ root: URL) -> NSMenuItem {
    let item = NSMenuItem(title: root.lastPathComponent, action: nil, keyEquivalent: "")
    item.image = titledIcon(folderIcon(root), side: 16)
    item.representedObject = root
    item.submenu = folderMenu(root)
    return item
  }

  /// Lists `folder`'s visible contents, sorted by name as Finder sorts them.
  private func items(in folder: URL) -> [NSMenuItem] {
    let urls: [URL]

    do {
      urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
    } catch {
      NSLog("FileJumpBar could not list \(folder.path): \(error)")
      return []
    }

    return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.map { url in
      let item = NSMenuItem(title: url.lastPathComponent, action: #selector(pick(_:)), keyEquivalent: "")
      item.target = self
      item.image = titledIcon(NSWorkspace.shared.icon(forFile: url.path), side: 16)
      item.representedObject = url

      // Prefetched by contentsOfDirectory, so this reads no disk; a miss means a plain file.
      do {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { item.submenu = folderMenu(url) }
      } catch {}

      return item
    }
  }

  /// An empty menu that lists `folder` as it opens, so deep trees are read only when browsed.
  private func folderMenu(_ folder: URL) -> NSMenu {
    let menu = NSMenu(title: folder.lastPathComponent)
    menu.delegate = self
    menu.identifier = NSUserInterfaceItemIdentifier(folder.path)
    return menu
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let path = menu.identifier?.rawValue else { return }

    menu.items = items(in: URL(filePath: path, directoryHint: .isDirectory))
  }

  @objc private func pick(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    onPick(url)
  }
}
