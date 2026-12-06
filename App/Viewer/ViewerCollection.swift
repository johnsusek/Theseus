import AppKit
import FolderKit

/// The collection view of the start page. A click on an item counts even when the item is already selected, Return and Space open
/// the selection, and a right click offers the item's menu with that item marked and the selection left alone.
final class ViewerCollectionView: NSCollectionView {
  var onClick: (IndexPath) -> Void = { _ in }
  /// Return, Enter or Space, with the key's event.
  var onOpen: (NSEvent) -> Void = { _ in }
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
    if [36, 76, 49].contains(event.keyCode) { return onOpen(event) }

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

/// An item of the start page: FolderKit's icon cell, as Finder's icon view draws one. The selection puts a gray backdrop behind the
/// picture and the selection color behind the name; the item under a context menu gets the backdrop alone.
final class ViewerIconItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("ViewerIconItem")
  let cell = FolderIconItemView()

  var isMenuTarget = false { didSet { updateMark() } }

  override var isSelected: Bool { didSet { updateMark() } }

  override func loadView() { view = cell }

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
    show(name: item.label, icon: icon, symbol: item.origin.symbol, toolTip: item.address, settings: settings)
  }

  func show(name: String, icon: NSImage, symbol: String?, toolTip: String?, settings: FolderIconViewSettings) {
    cell.configure(name: name, icon: icon, iconViewSettings: settings, selectionStyle: .icon, symbol: symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) })
    cell.toolTip = toolTip
    cell.setAccessibilityElement(true)
    cell.setAccessibilityRole(.button)
    cell.setAccessibilityLabel(name)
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

/// A section's title on the start page.
final class ViewerSectionHeader: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("ViewerSectionHeader")
  static let height = 36.0
  let title = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)

    title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    title.textColor = .secondaryLabelColor
    title.setAccessibilityRole(.staticText)
    title.translatesAutoresizingMaskIntoConstraints = false
    addSubview(title)
    NSLayoutConstraint.activate([
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
      title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSectionHeader is built in code") }

  /// Clicks on it land on the empty space around the items.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
