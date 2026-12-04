import AppKit
import FolderKit

/// The Viewer's view, the same in the window's right panel and in its own window: the selected page or file, with a grid of every item
/// on a glass panel floating over its bottom edge like the Dock, so the page shows through as it scrolls. The window's toolbar holds its
/// address, navigation and Find. The panel's icons wrap to its width; dragging its top edge or its sides resizes it.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  /// The least height the page or file keeps while the grid grows.
  private static let contentMinHeight = 80.0
  /// The gap between the glass panel and the Viewer's edges.
  private static let margin = 8.0

  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  private let content = ViewerContent()
  private let quickLooker = FolderQuickLookController()
  private let strip = ViewerStrip()
  private let glass = NSGlassEffectView()
  private let top = ViewerResizeHandle(cursor: .rowResize)
  private let left = ViewerResizeHandle(cursor: .columnResize)
  private let right = ViewerResizeHandle(cursor: .columnResize)
  private var stripHeight = NSLayoutConstraint()
  private var stripWidth = NSLayoutConstraint()
  private var dragStart = NSSize.zero

  override func loadView() {
    view = NSView()

    glass.cornerRadius = 22
    glass.contentView = strip

    for subview in [content, glass, top, left, right] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    // `viewDidLayout` sizes the panel to fit the Viewer. These sit just above the glass view's own hosting view, which hugs a 10 pt
    // size at the default low priority, and below the conversation's holding priority, so they never hold the Viewer open.
    stripHeight = glass.heightAnchor.constraint(equalToConstant: 0)
    stripHeight.priority = .defaultLow + 1
    stripWidth = glass.widthAnchor.constraint(equalToConstant: 0)
    stripWidth.priority = .defaultLow + 1

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      glass.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: Self.contentMinHeight),
      glass.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Self.margin),
      glass.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      glass.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -2 * Self.margin),
      stripHeight,
      stripWidth,
      top.centerYAnchor.constraint(equalTo: glass.topAnchor),
      top.heightAnchor.constraint(equalToConstant: 7),
      top.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 11),
      top.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -11),
      left.centerXAnchor.constraint(equalTo: glass.leadingAnchor),
      right.centerXAnchor.constraint(equalTo: glass.trailingAnchor)
    ] + [left, right].flatMap { side in
      [side.widthAnchor.constraint(equalToConstant: 7), side.topAnchor.constraint(equalTo: glass.topAnchor, constant: 11), side.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -11)]
    })

    for handle in [top, left, right] { handle.onBegin = { [unowned self] in dragStart = glass.frame.size } }

    // The panel stays centered, so a side moves half as far as the width changes.
    top.onDrag = { [unowned self] moved in resizeStrip(height: dragStart.height + moved.height) }
    left.onDrag = { [unowned self] moved in resizeStrip(width: dragStart.width - 2 * moved.width) }
    right.onDrag = { [unowned self] moved in resizeStrip(width: dragStart.width + 2 * moved.width) }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    content.file.onLink = { [unowned self] target in viewer?.show(target) }
    strip.onPresent = { [unowned self] id in viewer?.present(id) }
    strip.onRemove = { [unowned self] id in viewer?.remove(id) }
    strip.menuForItem = { [unowned self] id in
      let menu = NSMenu()

      menu.items = viewer?.menuItems(for: id) ?? []
      return menu
    }

    refresh()
  }

  func add(_ page: LivePage) {
    loadViewIfNeeded()
    content.add(page)
  }

  func remove(_ page: LivePage) { content.remove(page) }

  func stop() { content.file.stop() }

  /// Brings the view in line with the Viewer: its items and what is selected, in the view and in its window's toolbar.
  func refresh() {
    guard isViewLoaded, let viewer else { return }

    let items = viewer.items.filter { !$0.isPinned }
    let showsStrip = !items.isEmpty && !ViewerStrip.isOff
    let selected = viewer.selected

    for part in [glass, top, left, right] as [NSView] { part.isHidden = !showsStrip }

    strip.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
    view.needsLayout = true
    content.show(showing(selected, in: viewer))

    if let toolbar, toolbar.controller === self { toolbar.content = toolbarContent(selected, in: viewer) }

    if view.window?.windowController is ViewerWindowController { view.window?.title = selected?.label ?? String(localized: .viewerTitle) }
  }

  /// Fits the glass panel in the Viewer: the size the user dragged it to, or its fitted size, no wider than the Viewer and no taller
  /// than its rows or than the page or file's least height allows. The page or file keeps its end clear of the panel.
  override func viewDidLayout() {
    super.viewDidLayout()

    guard !glass.isHidden else { return content.bottomInset = 0 }

    let widest = max(ViewerStrip.leastWidth, view.bounds.width - 2 * Self.margin)
    let width = min(ViewerStrip.savedWidth > 0 ? ViewerStrip.savedWidth : strip.fittedWidth, widest)
    let tallest = max(ViewerStrip.leastHeight, view.safeAreaRect.height - Self.margin - Self.contentMinHeight)
    let wanted = ViewerStrip.savedHeight > 0 ? ViewerStrip.savedHeight : strip.fittedHeight(forWidth: width)
    let height = min(wanted, strip.contentHeight(forWidth: width), tallest)

    if stripWidth.constant != width { stripWidth.constant = width }

    if stripHeight.constant != height { stripHeight.constant = height }

    content.bottomInset = height + Self.margin
  }

  private func resizeStrip(width: Double) {
    ViewerStrip.savedWidth = min(max(width, ViewerStrip.leastWidth), view.bounds.width - 2 * Self.margin)
    view.needsLayout = true
  }

  private func resizeStrip(height: Double) {
    ViewerStrip.savedHeight = min(max(height, ViewerStrip.leastHeight), view.safeAreaRect.height - Self.margin - Self.contentMinHeight)
    view.needsLayout = true
  }

  private func selectedMenuItems() -> [NSMenuItem] { viewer.flatMap { viewer in viewer.selectedId.map(viewer.menuItems) } ?? [] }

  private func showing(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerContent.Showing {
    guard let selected else { return .nothing }

    if selected.kind == .file { return .file(URL(filePath: selected.address)) }

    if let page = viewer.shownPage { return .page(page) }

    return .cold(selected)
  }

  private func toolbarContent(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerToolbar.Content {
    guard let selected else { return .address }

    if selected.kind == .file {
      let url = URL(filePath: selected.address)

      return .file(url, isMarkdown: ViewerFileView.isMarkdown(url))
    }

    guard let page = viewer.shownPage else { return .page(address: selected.address, canGoBack: false, canGoForward: false, isLoading: false) }

    return .page(address: page.isBlank ? "" : page.url?.absoluteString ?? "", canGoBack: page.webView.canGoBack, canGoForward: page.webView.canGoForward, isLoading: page.webView.isLoading)
  }

  /// Puts the keyboard in the window's address field.
  func focusAddress() {
    loadViewIfNeeded()
    toolbar?.focusAddress()
  }

  func find(_ text: String, backwards: Bool) { content.file.find(text, backwards: backwards) }

  /// The file's thumbnail in the Attachments popover while it is open, or in the grid while it shows.
  private func cell(for url: URL) -> ViewerIconItem? {
    let id = ViewerItems.fileId(url)

    return viewer?.attachmentsController?.strip.cell(for: id) ?? strip.cell(for: id)
  }

  var isQuickLookShown: Bool { quickLooker.isShowing }

  /// Whether Quick Look shows `url`.
  func isQuickLooking(_ url: URL) -> Bool { quickLooker.isShowing && quickLooker.previewURL == url }

  func closeQuickLook() { quickLooker.close() }

  /// Shows Quick Look over the file's thumbnail, or over the Viewer when no thumbnail shows.
  func quickLook(_ url: URL) {
    guard let cell = cell(for: url) else { return quickLooker.show(url: url, relativeTo: view.bounds, of: view) }

    quickLooker.show(url: url, relativeTo: cell.view.bounds, of: cell.view)
  }

  /// Edits the file's name on its thumbnail; with no thumbnail showing there is nowhere to type it.
  func beginRename(_ url: URL) {
    guard let viewer, let cell = cell(for: url) else { return NSSound.beep() }

    cell.beginRename(url.lastPathComponent, settings: ViewerStrip.settings) { [weak viewer] name in viewer?.fileActions.rename(url, to: name) }
  }

  // MARK: Undo

  /// Undoes the file commands of the Viewer's menu while the Viewer has the keyboard and nothing in it takes undo itself.
  @objc func undo(_ sender: Any?) { viewer?.fileActions.undoStack.undo() }

  @objc func redo(_ sender: Any?) { viewer?.fileActions.undoStack.redo() }

  /// Gives the keyboard to the page or file showing.
  func focusContent() {
    guard let viewer else { return }

    if let page = viewer.shownPage { view.window?.makeFirstResponder(page.webView) } else if viewer.selected?.kind == .file { view.window?.makeFirstResponder(content.file.focusView) }
  }

  // MARK: Find

  private var findsInFile: Bool { viewer?.selected?.kind == .file && content.file.isMarkdown }

  /// WKWebView has no find bar of its own, so the menu's find items drive the toolbar's Find field while a Markdown file shows.
  override func performTextFinderAction(_ sender: Any?) {
    guard findsInFile, let action = (sender as? NSMenuItem).flatMap({ NSTextFinder.Action(rawValue: $0.tag) }) else { return }

    switch action {
    case .showFindInterface: _ = toolbar?.focusFind()
    case .nextMatch: find(toolbar?.findText ?? "", backwards: false)
    case .previousMatch: find(toolbar?.findText ?? "", backwards: true)
    case .hideFindInterface: focusContent()
    default: break
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let undoStack = viewer?.fileActions.undoStack, menuItem.action == #selector(undo(_:)) || menuItem.action == #selector(redo(_:)) {
      let isUndo = menuItem.action == #selector(undo(_:))

      menuItem.title = isUndo ? undoStack.undoMenuItemTitle : undoStack.redoMenuItemTitle
      return isUndo ? undoStack.canUndo : undoStack.canRedo
    }

    guard menuItem.action == #selector(performTextFinderAction(_:)) else { return true }
    guard findsInFile, let action = NSTextFinder.Action(rawValue: menuItem.tag) else { return false }

    return [.showFindInterface, .nextMatch, .previousMatch, .hideFindInterface].contains(action)
  }
}

