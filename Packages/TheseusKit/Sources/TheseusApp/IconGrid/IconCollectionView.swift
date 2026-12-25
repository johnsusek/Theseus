import AppKit
import FolderKit

/// An icon view that selects like Finder's: a click selects, Command and Shift add to the selection, and a drag across empty space
/// draws a marquee. A double click opens the item under it, Return opens the selection, Space toggles Quick Look, Delete reaches the
/// owner where it takes the key, and a right click offers the item's menu with that item marked and the selection left alone.
final class IconCollectionView: NSCollectionView {
  var onDoubleClick: (IndexPath) -> Void = { _ in }
  var onOpen: () -> Void = {}
  var onSpace: () -> Void = {}
  var onDelete: (() -> Void)?
  var menuForItem: (IndexPath) -> NSMenu? = { _ in nil }
  private var menuTarget: IndexPath?
  private var keyObservers: [NSObjectProtocol] = []

  /// Whether the selection draws in the accent color: the view takes keystrokes in the key window.
  var isEmphasized: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

  private let clickAlongside = ClickAlongside()

  // A click recognizer instead of a mouseDown override, which would turn off the collection view's own selection gestures.
  override init(frame: NSRect) {
    super.init(frame: frame)
    let click = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
    click.numberOfClicksRequired = 2
    click.delegate = clickAlongside
    addGestureRecognizer(click)
  }

  required init?(coder: NSCoder) { fatalError("IconCollectionView is built in code") }

  isolated deinit {
    for observer in keyObservers { NotificationCenter.default.removeObserver(observer) }
  }

  @objc private func doubleClicked(_ click: NSClickGestureRecognizer) {
    guard let index = indexPathForItem(at: click.location(in: self)) else { return }

    onDoubleClick(index)
  }

  override func keyDown(with event: NSEvent) {
    // Return and Enter.
    if [36, 76].contains(event.keyCode) { return onOpen() }

    if event.keyCode == 49 { return onSpace() }

    // Delete and Forward Delete.
    if [51, 117].contains(event.keyCode), let onDelete { return onDelete() }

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
    (menuTarget.flatMap(item(at:)) as? IconGridItem)?.isMenuTarget = false
    menuTarget = index
    (index.flatMap(item(at:)) as? IconGridItem)?.isMenuTarget = true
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
    for item in visibleItems() { (item as? IconGridItem)?.updateMark() }
  }
}

/// An icon view's item: FolderKit's icon cell, as Finder's icon view draws one. The selection puts a gray backdrop behind the
/// picture and the selection color behind the name; the item under a context menu gets the backdrop alone. A drag shows the icon
/// and the name as Finder's does.
final class IconGridItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("IconGridItem")
  private let cell = FolderIconItemView()

  var isMenuTarget = false { didSet { updateMark() } }

  override var isSelected: Bool { didSet { updateMark() } }

  override func loadView() { view = cell }

  override var draggingImageComponents: [NSDraggingImageComponent] { cell.draggingImageComponents }

  /// Edits the item's name in place, with the name selected up to its extension, and hands the typed name to `commit` unless
  /// Escape calls `cancel`; false when the name field can't take the keyboard, which leaves the item as it was.
  @discardableResult
  func beginRename(_ name: String, settings: FolderIconViewSettings, commit: @escaping (String) -> Void, cancel: @escaping () -> Void = {}) -> Bool {
    let end = { [weak self] in
      self?.cell.endRename()
      self?.view.window?.makeFirstResponder(self?.collectionView)
    }

    cell.configureForRename(initialText: name, textSize: settings.textSize, commit: { typed in
      end()
      commit(typed)
    }, cancel: {
      end()
      cancel()
    })

    guard let field = cell.renameField, view.window?.makeFirstResponder(field) == true else {
      cell.endRename()
      return false
    }

    field.currentEditor()?.selectedRange = NSRange(location: 0, length: ((name as NSString).deletingPathExtension as NSString).length)
    return true
  }

  func show(name: String, icon: NSImage, toolTip: String, settings: FolderIconViewSettings) {
    cell.configure(name: name, icon: icon, iconViewSettings: settings, selectionStyle: .icon)
    cell.toolTip = toolTip
    cell.setAccessibilityElement(true)
    cell.setAccessibilityRole(.button)
    cell.setAccessibilityLabel(name)
    updateMark()
  }

  func updateMark() {
    cell.isEmphasized = (collectionView as? IconCollectionView)?.isEmphasized == true

    if isSelected {
      cell.mark = .selected
    } else {
      cell.mark = isMenuTarget ? .focused : .plain
    }
  }
}

/// A section's title in an icon view.
final class IconGridHeader: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("IconGridHeader")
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
  required init?(coder: NSCoder) { fatalError("IconGridHeader is built in code") }

  /// Clicks on it land on the empty space around the items.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Lets the item click recognizer run alongside the collection view's own selection recognizers.
private final class ClickAlongside: NSObject, NSGestureRecognizerDelegate {
  func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer) -> Bool { true }
}
