import AppKit
import TheseusCore

/// Items for each group of projects, separated: the folder icon and name, with a badge counting the sessions that need input. Each item carries its folder.
@MainActor
public func projectItems(_ groups: [[ProjectEntry]], action: Selector, target: AnyObject?) -> [NSMenuItem] {
  var items: [NSMenuItem] = []

  for group in groups where !group.isEmpty {
    if !items.isEmpty { items.append(.separator()) }

    for entry in group {
      let item = NSMenuItem(title: entry.name, action: action, keyEquivalent: "")
      item.target = target
      item.representedObject = entry.path
      item.toolTip = projectTip(entry.path, abbreviated: false)
      let icon = folderIcon(entry.path).copy() as? NSImage

      // A symbol has its menu size already.
      if icon?.isTemplate != true { icon?.size = NSSize(width: 16, height: 16) }

      item.showImage(icon)

      if entry.waiting > 0 { item.badge = NSMenuItemBadge(count: entry.waiting) }

      items.append(item)
    }
  }

  return items
}

/// Finder's icon for `folder`, custom icons included, read once per folder. A project path can be a symlink, such as `/tmp` for
/// `/private/tmp`, so the icon comes from the real folder rather than showing the alias arrow. A project made by name alone shows a
/// symbol, since its folder is not the user's.
@MainActor
func folderIcon(_ folder: URL) -> NSImage {
  if let icon = folderIcons[folder.path] { return icon }
  if isFolderless(folder), let symbol = NSImage(systemSymbolName: "briefcase", accessibilityDescription: nil) { return symbol }

  var real = folder.path

  do {
    real = try folder.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath ?? folder.path
  } catch CocoaError.fileReadNoSuchFile {
  } catch {
    log.error("Could not resolve the project folder \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
  }

  let icon = NSWorkspace.shared.icon(forFile: real)
  folderIcons[folder.path] = icon
  return icon
}

@MainActor private var folderIcons: [String: NSImage] = [:]
