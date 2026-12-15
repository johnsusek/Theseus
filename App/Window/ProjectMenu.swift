import AppKit
import TheseusCore

/// A menu item's status mark, in an image `slots` marks wide, so every item of one menu has the same width and the names line up. Nil
/// when no item of the menu has a mark.
@MainActor
func menuStatusImage(_ mark: Mark?, slots: Int) -> NSImage? {
  guard slots > 0 else { return nil }

  let slot = 16.0
  let image = NSImage(size: NSSize(width: Double(slots) * slot, height: slot), flipped: false) { rect in
    // Drawn when the menu draws, so the colors follow its appearance.
    guard let symbol = mark?.image else { return true }

    let size = symbol.size
    symbol.draw(in: NSRect(x: (slot - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
    return true
  }

  image.accessibilityDescription = mark?.label
  return image
}

/// Items for each group of projects, separated: the name after the waiting mark when sessions need input, and a check on `current`. Each item carries its folder. A menu that lists other marked rows too passes the `slots` they share.
@MainActor
func projectItems(_ groups: [[ProjectEntry]], current: URL?, action: Selector, target: AnyObject?, slots shared: Int? = nil) -> [NSMenuItem] {
  let slots = shared ?? (groups.joined().contains { $0.waiting > 0 } ? 1 : 0)
  var items: [NSMenuItem] = []

  for group in groups where !group.isEmpty {
    if !items.isEmpty { items.append(.separator()) }

    for entry in group {
      let item = NSMenuItem(title: entry.name, action: action, keyEquivalent: "")
      item.target = target
      item.representedObject = entry.path
      item.toolTip = entry.path.path
      item.image = menuStatusImage(entry.waiting > 0 ? StatusMark.waiting.mark : nil, slots: slots)
      item.state = entry.path.path == current?.path ? .on : .off

      // macOS 27 hides menu item images unless asked to show them.
      if #available(macOS 27, *), item.image != nil { item.preferredImageVisibility = .visible }

      items.append(item)
    }
  }

  return items
}

/// Finder's icon for `folder`, custom icons included, read once per folder. A project path can be a symlink, such as `/tmp` for
/// `/private/tmp`, so the icon comes from the real folder rather than showing the alias arrow.
@MainActor
func folderIcon(_ folder: URL) -> NSImage {
  if let icon = folderIcons[folder.path] { return icon }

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
