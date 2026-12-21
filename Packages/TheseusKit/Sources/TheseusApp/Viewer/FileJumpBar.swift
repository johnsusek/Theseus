import AppKit
import TheseusUI

/// The jump bar across the top of the Viewer while it shows a file: the project, then each folder down to the file. Each menu lists
/// the folder its segment sits in, with folders as submenus.
final class FileJumpBar: JumpBar, NSMenuDelegate {
  /// Opens a file picked from a menu.
  var onPick: (URL) -> Void = { _ in }
  /// Scrolls the Markdown file to a heading picked from the last segment, by its 1-based line.
  var onPickLine: (Int) -> Void = { _ in }

  /// Shows the path to `file` from the project, or from `notes`, the project's notes folder, whose segment reads Notes. Hides the bar
  /// for nil or a file in neither. A Markdown file's text view adds a last segment for the heading at its caret, whose menu lists every heading.
  func show(file: URL?, project: URL, notes: URL? = nil, markdown: NSTextView? = nil) {
    let path = file?.standardizedFileURL.path ?? ""
    guard let root = [project, notes].compactMap(\.self).first(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) else { return setHidden(true) }

    let rootTitle = root == notes ? String(localized: .filesNotes) : root.lastPathComponent
    var urls = [root]

    for name in path.dropFirst(root.standardizedFileURL.path.count + 1).split(separator: "/") { urls.append(urls[urls.count - 1].appending(path: String(name))) }

    var segments = urls.enumerated().map { index, url in
      let item = NSMenuItem(title: index == 0 ? rootTitle : url.lastPathComponent, action: nil, keyEquivalent: "")
      item.image = index == 0 ? folderIcon(root) : NSWorkspace.shared.icon(forFile: url.path)
      return item
    }
    let headings = markdown.map { headings(in: $0.string) } ?? []
    var current: Int?

    if let markdown, !headings.isEmpty {
      let text = markdown.string as NSString
      let before = text.substring(to: min(markdown.selectedRange().location, text.length))
      let caretLine = before.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
      let shown = headings.lastIndex { $0.line <= caretLine } ?? 0
      current = shown
      let item = NSMenuItem(title: headings[shown].title, action: nil, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: "number", accessibilityDescription: nil)
      segments.append(item)
    }

    show(segments)
    fill = { [unowned self] index in
      if index == urls.count {
        let items = headings.map { heading in
          let item = NSMenuItem(title: heading.title, action: #selector(pickHeading(_:)), keyEquivalent: "")
          item.target = self
          item.tag = heading.line
          item.indentationLevel = heading.level - 1
          return item
        }
        return (items, current.map { items[$0] })
      }

      let items = index == 0 ? [rootItem(root, title: rootTitle)] : items(in: urls[index - 1])
      return (items, items.first { ($0.representedObject as? URL)?.standardizedFileURL == urls[index].standardizedFileURL })
    }
    setHidden(false)
  }

  private func setHidden(_ hidden: Bool) {
    if isHidden != hidden { isHidden = hidden }
  }

  /// The first segment's menu: the project or notes folder, whose submenu lists its top level.
  private func rootItem(_ root: URL, title: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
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

    menu.items = fitted(items(in: URL(filePath: path, directoryHint: .isDirectory)))
  }

  /// The ATX headings (`## Title`) of Markdown `text`, outside fenced code, with their 1-based lines.
  private func headings(in text: String) -> [(level: Int, title: String, line: Int)] {
    var found: [(level: Int, title: String, line: Int)] = []
    var fence: String?
    var line = 0

    text.enumerateLines { raw, _ in
      line += 1
      let trimmed = raw.trimmingCharacters(in: .whitespaces)

      if let open = fence {
        if trimmed.hasPrefix(open) { fence = nil }
        return
      }

      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return fence = String(trimmed.prefix(3)) }

      let level = trimmed.prefix { $0 == "#" }.count
      guard (1...6).contains(level), raw.prefix(while: { $0 == " " }).count < 4 else { return }

      let rest = trimmed.dropFirst(level)
      guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return }

      let title = rest.trimmingCharacters(in: .whitespaces).replacing(/\s+#+$/, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
      guard !title.isEmpty else { return }

      found.append((level, title, line))
    }

    return found
  }

  @objc private func pickHeading(_ sender: NSMenuItem) { onPickLine(sender.tag) }

  @objc private func pick(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    onPick(url)
  }
}
