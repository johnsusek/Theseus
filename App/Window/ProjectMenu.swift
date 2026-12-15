import AppKit
import TheseusCore

/// A project's status strip: its marks, one per slot, in an image `slots` slots wide, so every item of one menu has the same width
/// and the names line up. Nil when no item of the menu has a mark.
@MainActor
func statusStrip(_ marks: [StatusMark], slots: Int) -> NSImage? {
  guard slots > 0 else { return nil }

  let slot = 10.0
  let image = NSImage(size: NSSize(width: Double(slots) * slot, height: 12), flipped: false) { rect in
    // Drawn when the menu draws, so the colors follow its appearance.
    for (index, mark) in marks.enumerated() {
      let configuration = NSImage.SymbolConfiguration(pointSize: statusDotSize, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [mark.color]))
      guard let symbol = NSImage(systemSymbolName: mark.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { continue }

      let size = symbol.size
      symbol.draw(in: NSRect(x: Double(index) * slot + (slot - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
    }

    return true
  }

  image.accessibilityDescription = marks.map(\.title).joined(separator: ", ")
  return image
}

/// Items for each group of projects, separated: the name after an orange dot when sessions need input, and a check on `current`. Each item carries its folder. A menu that lists other marked rows too passes the `slots` they share.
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
      item.image = statusStrip(entry.waiting > 0 ? [.waiting] : [], slots: slots)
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
