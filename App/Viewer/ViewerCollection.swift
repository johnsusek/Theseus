import AppKit
import FolderKit

/// The collection view under the Viewer's strip and its grid. A click on an item counts even when the item is already selected,
/// Return and Space open the selection, and a right click offers the item's menu with that item marked and the selection left alone.
final class ViewerCollectionView: NSCollectionView {
  var onClick: (IndexPath) -> Void = { _ in }
  var onOpen: () -> Void = {}
  var menuForItem: (IndexPath) -> NSMenu? = { _ in nil }
  private var menuTarget: IndexPath?
  private var keyObservers: [NSObjectProtocol] = []

  /// Whether the selection draws in the accent color: the view takes keystrokes in the key window.
  var isEmphasized: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

  isolated deinit {
    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
  }

  override func mouseDown(with event: NSEvent) {
    let index = indexPathForItem(at: convert(event.locationInWindow, from: nil))

    super.mouseDown(with: event)

    if let index, event.modifierFlags.intersection([.command, .shift, .control]).isEmpty { onClick(index) }
  }

  override func keyDown(with event: NSEvent) {
    // Return, Enter and Space.
    if [36, 76, 49].contains(event.keyCode) { return onOpen() }

    super.keyDown(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let index = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let menu = menuForItem(index) else { return nil }

    mark(index)
    return menu
  }

  override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
    super.didCloseMenu(menu, with: event)
    mark(nil)
  }

  private func mark(_ index: IndexPath?) {
    (menuTarget.flatMap(item(at:)) as? ViewerIconItem)?.isMenuTarget = false
    menuTarget = index
    (index.flatMap(item(at:)) as? ViewerIconItem)?.isMenuTarget = true
  }

  override func becomeFirstResponder() -> Bool {
    defer { updateMarks() }
    return super.becomeFirstResponder()
  }

  override func resignFirstResponder() -> Bool {
    defer { updateMarks() }
    return super.resignFirstResponder()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }

    keyObservers = window.map { window in
      [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
        NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.updateMarks() } }
      }
    } ?? []
  }

  private func updateMarks() {
    for item in visibleItems() { (item as? ViewerIconItem)?.updateMark() }
  }
}

/// An item of the strip or the grid: FolderKit's icon cell, as Finder's icon view draws one. The selection puts a gray backdrop
/// behind the picture and the selection color behind the name; the item under a context menu gets the backdrop alone.
final class ViewerIconItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("ViewerIconItem")
  private let cell = FolderIconItemView()

  var isMenuTarget = false { didSet { updateMark() } }

  override var isSelected: Bool { didSet { updateMark() } }

  override func loadView() { view = cell }

  func show(_ item: ViewerItem, icon: NSImage, settings: FolderIconViewSettings) {
    cell.configure(name: item.label, icon: icon, iconViewSettings: settings, selectionStyle: .icon)
    cell.toolTip = item.address
    cell.setAccessibilityElement(true)
    cell.setAccessibilityRole(.button)
    cell.setAccessibilityLabel(item.label)
    updateMark()
  }

  func updateMark() {
    cell.isEmphasized = (collectionView as? ViewerCollectionView)?.isEmphasized == true

    if isSelected {
      cell.mark = .selected
    } else {
      cell.mark = isMenuTarget ? .focused : .plain
    }
  }
}
