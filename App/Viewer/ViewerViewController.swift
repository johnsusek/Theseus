import AppKit
import WebKit
import FolderKit
import MacTabs

/// The Viewer's view, the same in the window's right panel and in its own window: the selected page or file above a glass panel holding
/// a grid of every item. The window's toolbar holds its address, navigation and Find. The panel's icons wrap to its width; dragging its
/// top edge resizes it.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  /// The least height the page or file keeps while the grid grows.
  private static let contentMinHeight = 80.0

  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  private let content = ViewerContent()
  private let quickLooker = FolderQuickLookController()
  private let strip = ViewerStrip()
  private let fileTabStrip = TabStrip()
  private var fileTabHeight: NSLayoutConstraint!
  private let glass = NSGlassEffectView()
  private let top = ViewerResizeHandle(cursor: .rowResize)
  private var stripHeight = NSLayoutConstraint()
  private var contentAboveStrip = NSLayoutConstraint()
  private var contentToBottom = NSLayoutConstraint()
  private var dragStart = 0.0
  /// The shown page, whose color tints the panel the way Safari tints its toolbar.
  private weak var tintSource: WKWebView?
  private var tintWatch: [NSKeyValueObservation] = []

  override func loadView() {
    view = NSView()

    glass.cornerRadius = 0
    glass.contentView = strip

    for subview in [fileTabStrip, content, glass, top] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    // `viewDidLayout` sizes the panel to fit the Viewer. This sits just above the glass view's own hosting view, which hugs a 10 pt
    // size at the default low priority, and below the conversation's holding priority, so it never holds the Viewer open.
    stripHeight = glass.heightAnchor.constraint(equalToConstant: 0)
    stripHeight.priority = .defaultLow + 1
    contentAboveStrip = content.bottomAnchor.constraint(equalTo: glass.topAnchor)
    contentToBottom = content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    fileTabStrip.showsNewTab = false
    fileTabStrip.onAction = { [weak self] in self?.viewer?.handleFileTab($0) }
    fileTabHeight = fileTabStrip.heightAnchor.constraint(equalToConstant: 0)

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      fileTabHeight,
      fileTabStrip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      fileTabStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      fileTabStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      content.topAnchor.constraint(equalTo: fileTabStrip.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      glass.topAnchor.constraint(greaterThanOrEqualTo: fileTabStrip.bottomAnchor, constant: Self.contentMinHeight),
      glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stripHeight,
      top.centerYAnchor.constraint(equalTo: glass.topAnchor),
      top.heightAnchor.constraint(equalToConstant: 7),
      top.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
      top.trailingAnchor.constraint(equalTo: glass.trailingAnchor)
    ])

    top.onBegin = { [unowned self] in dragStart = glass.frame.height }
    top.onDrag = { [unowned self] moved in
      ViewerStrip.savedHeight = min(max(dragStart + moved.height, ViewerStrip.leastHeight), view.safeAreaRect.height - fileTabHeight.constant - Self.contentMinHeight)
      view.needsLayout = true
    }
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
    var fileTabs = viewer.fileTabs
    fileTabs.deselect()

    if let selected, selected.kind == .file { fileTabs.select(selected.address) }

    fileTabStrip.render(fileTabs)
    fileTabStrip.isHidden = fileTabs.items.isEmpty
    fileTabHeight.constant = fileTabs.items.isEmpty ? 0 : TabStrip.height

    for part in [glass, top] as [NSView] { part.isHidden = !showsStrip }

    contentToBottom.isActive = !showsStrip
    contentAboveStrip.isActive = showsStrip

    glass.tintColor = nil

    let webView = selected?.kind == .file ? nil : viewer.shownPage?.webView

    if webView !== tintSource {
      let changed: @Sendable (WKWebView, Any) -> Void = { [weak self] _, _ in MainActor.assumeIsolated { self?.tintPanel() } }

      tintSource = webView
      tintWatch = webView.map { [$0.observe(\.themeColor, changeHandler: changed), $0.observe(\.underPageBackgroundColor, changeHandler: changed)] } ?? []
    }

    tintPanel()

    strip.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
    view.needsLayout = true
    content.show(showing(selected, in: viewer))

    if let toolbar, toolbar.controller === self { toolbar.content = toolbarContent(selected, in: viewer) }

    if view.window?.windowController is ViewerWindowController { view.window?.title = selected?.label ?? String(localized: .viewerTitle) }
  }

  /// Fits the glass panel in the Viewer: the height the user dragged it to, or its fitted height, no taller than its rows or than the
  /// page or file's least height allows.
  override func viewDidLayout() {
    super.viewDidLayout()

    guard !glass.isHidden else { return }

    let width = view.bounds.width
    let tallest = max(ViewerStrip.leastHeight, view.safeAreaRect.height - fileTabHeight.constant - Self.contentMinHeight)
    let wanted = ViewerStrip.savedHeight > 0 ? ViewerStrip.savedHeight : strip.fittedHeight(forWidth: width)
    let height = min(wanted, strip.contentHeight(forWidth: width), tallest)

    if stripHeight.constant != height { stripHeight.constant = height }
  }

  /// The page's theme color, or else its background color, which WebKit samples from the page.
  private func tintPanel() {
    guard let tintSource else { return }

    glass.tintColor = tintSource.themeColor ?? tintSource.underPageBackgroundColor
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
  func closeFocusedFileTab(in window: NSWindow) -> Bool {
    guard isViewLoaded, let viewer, let selected = viewer.selected, selected.kind == .file,
          viewer.fileTabs.items.contains(where: { $0.id == selected.address }),
          let focus = window.firstResponder as? NSView,
          focus.isDescendant(of: fileTabStrip) || focus.isDescendant(of: content.file) else { return false }

    viewer.handleFileTab(.close(selected.address))
    return true
  }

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

