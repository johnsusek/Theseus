import AppKit

/// The collection view under the Viewer's strip and its grid. A click on an item counts even when the item is already selected,
/// Return and Space open the selection, and a right click offers the item's menu with a ring on that item and the selection left alone.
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
    (menuTarget.flatMap(item(at:)) as? ViewerCell)?.isMenuTarget = false
    menuTarget = index
    (index.flatMap(item(at:)) as? ViewerCell)?.isMenuTarget = true
  }

  override func becomeFirstResponder() -> Bool {
    defer { redrawSelection() }
    return super.becomeFirstResponder()
  }

  override func resignFirstResponder() -> Bool {
    defer { redrawSelection() }
    return super.resignFirstResponder()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }

    keyObservers = window.map { window in
      [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
        NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.redrawSelection() } }
      }
    } ?? []
  }

  private func redrawSelection() {
    for item in visibleItems() { item.view.needsDisplay = true }
  }
}

/// An item of the strip or the grid: its picture and its text, which a subclass lays out.
class ViewerCell: NSCollectionViewItem {
  let picture = ViewerThumbnailView()
  /// The item under a context menu, which draws a ring.
  var isMenuTarget = false { didSet { view.needsDisplay = true } }

  override var isSelected: Bool { didSet { view.needsDisplay = true } }

  var isEmphasized: Bool { (collectionView as? ViewerCollectionView)?.isEmphasized == true }

  func show(_ item: ViewerItem, image: NSImage?) {
    picture.kind = item.kind
    picture.image = image
    view.toolTip = item.address
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.button)
    view.setAccessibilityLabel(item.label)
  }

  /// The ring a right click draws around the item it is on.
  func drawMenuRing(in rect: NSRect, radius: Double) {
    guard isMenuTarget else { return }

    let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)

    ring.lineWidth = 2
    NSColor.controlAccentColor.setStroke()
    ring.stroke()
  }
}

/// A flipped view that hands its drawing to its cell.
final class ViewerCellView: NSView {
  var onDraw: (NSRect) -> Void = { _ in }
  var onLayout: (NSRect) -> Void = { _ in }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) { onDraw(bounds) }

  override func layout() {
    super.layout()
    onLayout(bounds)
  }
}
