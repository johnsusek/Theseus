import AppKit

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

/// Items for each group of projects, separated: the name after its status strip, a badge counting the sessions that need input, a
/// check on `current`, and with `newWindow` an Option alternate, sent to the app delegate, that opens the project in a new window.
/// Each item carries its folder.
@MainActor
func projectItems(_ groups: [[ProjectEntry]], current: URL?, action: Selector, target: AnyObject?, newWindow: Selector? = nil) -> [NSMenuItem] {
  let slots = markSlots(groups.flatMap(\.self))
  var items: [NSMenuItem] = []

  for group in groups where !group.isEmpty {
    if !items.isEmpty { items.append(.separator()) }

    for entry in group {
      var made = [NSMenuItem(title: entry.name, action: action, keyEquivalent: "")]

      if let newWindow {
        let alternate = NSMenuItem(title: "\(entry.name) in New Window", action: newWindow, keyEquivalent: "")
        alternate.target = NSApp.delegate
        alternate.isAlternate = true
        alternate.keyEquivalentModifierMask = .option
        made.append(alternate)
      }

      made[0].target = target

      for item in made {
        item.representedObject = entry.path
        item.toolTip = entry.path.path
        item.image = statusStrip(entry.marks, slots: slots)
        item.state = entry.path.path == current?.path ? .on : .off
        item.badge = entry.waiting > 0 ? NSMenuItemBadge(count: entry.waiting) : nil
      }

      items += made
    }
  }

  return items
}

/// The sidebar's project pull-down. Its title is the window's project, with the Needs Input mark while another project needs input;
/// its menu is filled each time it opens.
final class ProjectPullDown: NSPopUpButton {
  var fill: (NSMenu) -> Void = { _ in }
  /// A pull-down shows its first item as its title, and leaves it out of the menu.
  private let titleItem = NSMenuItem()

  init() {
    super.init(frame: .zero, pullsDown: true)
    isBordered = false
    menu?.items = [titleItem]
    NotificationCenter.default.addObserver(self, selector: #selector(willPopUp(_:)), name: NSPopUpButton.willPopUpNotification, object: self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectPullDown is built in code") }

  func show(project name: String, othersWaiting: Bool) {
    titleItem.title = name
    titleItem.image = othersWaiting ? statusStrip([.waiting], slots: 1) : nil
    toolTip = othersWaiting ? "Switch Project (another project needs input)" : "Switch Project"
    setAccessibilityLabel(othersWaiting ? "Project, another project needs input" : "Project")
    synchronizeTitleAndSelectedItem()
  }

  @objc private func willPopUp(_ notification: Notification) {
    guard let menu else { return }

    menu.removeAllItems()
    menu.addItem(titleItem)
    fill(menu)
  }
}
