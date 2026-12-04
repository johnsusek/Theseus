import AppKit
import FolderKit

/// The collection view of the Viewer's grid. A click on an item counts even when the item is already selected,
/// Return and Space open the selection, and a right click offers the item's menu with that item marked and the selection left alone.
final class ViewerCollectionView: NSCollectionView {
  var onClick: (IndexPath) -> Void = { _ in }
  var onOpen: () -> Void = {}
  /// Takes Space in place of `onOpen` when set.
  var onSpace: (() -> Void)?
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
    if event.keyCode == 49, let onSpace { return onSpace() }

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

/// An item of the grid: FolderKit's icon cell, as Finder's icon view draws one. The selection puts a gray backdrop
/// behind the picture and the selection color behind the name; the item under a context menu gets the backdrop alone.
/// An item the user can remove shows a close button on the picture's corner while the pointer is over it.
final class ViewerIconItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("ViewerIconItem")
  private let cell = FolderIconItemView()
  private let close = NSButton()
  private var closeX: NSLayoutConstraint?
  private var closeY: NSLayoutConstraint?

  var isMenuTarget = false { didSet { updateMark() } }
  var onRemove: (() -> Void)? { didSet { updateClose() } }

  override var isSelected: Bool { didSet { updateMark() } }

  override func loadView() {
    view = cell

    let symbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .regular).applying(.init(paletteColors: [.white, NSColor(white: 0.25, alpha: 0.85)])))

    close.image = symbol
    close.isBordered = false
    close.imagePosition = .imageOnly
    close.isHidden = true
    close.target = self
    close.action = #selector(remove)
    close.setAccessibilityLabel(String(localized: .viewerItemRemove))
    close.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(close)
    closeX = close.centerXAnchor.constraint(equalTo: cell.centerXAnchor)
    closeY = close.centerYAnchor.constraint(equalTo: cell.topAnchor)
    NSLayoutConstraint.activate([closeX, closeY].compactMap(\.self))
    cell.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }

  @objc private func remove() { onRemove?() }

  override func mouseEntered(with event: NSEvent) { updateClose() }

  override func mouseExited(with event: NSEvent) { updateClose() }

  /// Edits the item's name in place, with the name selected up to its extension, and hands the typed name to `commit` unless
  /// Escape cancels.
  func beginRename(_ name: String, settings: FolderIconViewSettings, commit: @escaping (String) -> Void) {
    let end = { [weak self] in
      self?.cell.endRename()
      self?.view.window?.makeFirstResponder(self?.collectionView)
    }

    cell.configureForRename(initialText: name, textSize: settings.textSize, commit: { typed in
      end()
      commit(typed)
    }, cancel: end)

    guard let field = cell.renameField, view.window?.makeFirstResponder(field) == true else { return }

    field.currentEditor()?.selectedRange = NSRange(location: 0, length: ((name as NSString).deletingPathExtension as NSString).length)
  }

  func show(_ item: ViewerItem, icon: NSImage, settings: FolderIconViewSettings) {
    cell.configure(name: item.label, icon: icon, iconViewSettings: settings, selectionStyle: .icon, symbol: item.origin.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) })
    cell.toolTip = item.address
    cell.setAccessibilityElement(true)
    cell.setAccessibilityRole(.button)
    cell.setAccessibilityLabel(item.label)
    // On the top left corner of a page's card, which is three quarters as tall as wide and centered in the icon square.
    closeX?.constant = -settings.iconSize / 2
    closeY?.constant = FolderIconViewSettings.iconTopInset + (settings.iconSize - (settings.iconSize * 0.75).rounded()) / 2
    updateMark()
    updateClose()
  }

  /// Reads where the pointer is, because a reused item may already be under it.
  private func updateClose() {
    guard let window = view.window else { return close.isHidden = true }

    close.isHidden = onRemove == nil || !view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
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

/// The line above a group of items after the first.
final class ViewerSeparatorView: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("ViewerSeparatorView")
  static let height = 11.0

  override init(frame: NSRect) {
    super.init(frame: frame)

    let line = NSBox()

    line.boxType = .separator
    line.translatesAutoresizingMaskIntoConstraints = false
    addSubview(line)
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      line.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSeparatorView is built in code") }

  /// Clicks on it land on the empty space around the items.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
