import AppKit
import TabKit
import WebKit

/// The Viewer's view in the window's right panel: the selected page or file, or the start page. Its
/// tab strip sits in the window's toolbar with navigation, and clicking the selected tab edits its address, like Safari's. Find opens a
/// bar under the toolbar.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  /// Placed by the toolbar of the window that holds the view.
  let strip = TabStrip()
  private let content = ViewerContent()
  private let findBar = ViewerFindBar()

  override func loadView() {
    view = NSView()

    let column = NSStackView(views: [findBar, content])
    column.orientation = .vertical
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    findBar.isHidden = true
    view.addSubview(column)

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      findBar.widthAnchor.constraint(equalTo: column.widthAnchor),
      content.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])

    strip.minimumTabWidth = 100
    strip.allowsTearOff = false
    // A glass track blurs what scrolls under the toolbar, where a fill would show through the tabs.
    strip.hasGlassTrack = true
    strip.editsSelectedTab = true
    strip.fieldPlaceholder = String(localized: .viewerAddress)
    strip.onAction = { [unowned self] action in viewer?.handle(action) }
    strip.showsNewTab = false
    strip.titleFont = .systemFont(ofSize: NSFont.systemFontSize)
    // Safari's lone address field.
    strip.loneTabWidth = 280
    strip.loneTabCenteringView = view
    // Quick Look shows only from the start page; a tab already shows its file.
    strip.menuItems = { [unowned self] id in (viewer?.menuItems(for: id) ?? []).filter { $0.action != #selector(FileActions.quickLookFiles(_:)) } }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    content.file.onLink = { [unowned self] target in viewer?.show(target) }
    findBar.onFind = { [unowned self] text, backwards in find(text, backwards: backwards) }
    findBar.onClose = { [unowned self] in closeFind() }
    content.home.onChoose = { [unowned self] id in viewer?.present(id) }
    content.home.onOpenImage = { [unowned self] url in viewer?.show(.file(url, preview: true)) }
    content.home.menuForItem = { [unowned self] id in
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

  /// Brings the view in line with the Viewer: its tabs and what is selected, in the view and in its window's toolbar.
  func refresh() {
    guard isViewLoaded, let viewer else { return }

    let selected = viewer.selected

    strip.group = viewer.tabs.group
    content.show(showing(selected, in: viewer))

    if !canFind { findBar.isHidden = true }

    if let toolbar, toolbar.controller === self { toolbar.content = toolbarContent(selected, in: viewer) }
  }

  private func selectedMenuItems() -> [NSMenuItem] {
    (viewer.flatMap { viewer in viewer.selectedId.map(viewer.menuItems) } ?? []).filter { $0.action != #selector(FileActions.quickLookFiles(_:)) }
  }

  private func showing(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerContent.Showing {
    guard let selected else { return .home(viewer.kept, viewer.images, viewer.thumbnails) }

    if selected.kind == .file { return .file(URL(filePath: selected.address)) }

    if let page = viewer.shownPage { return .page(page) }

    return .cold(selected)
  }

  private func toolbarContent(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerToolbar.Content {
    guard let selected else { return .empty }

    if selected.kind == .file { return .file }

    guard let page = viewer.shownPage else { return .page(canGoBack: false, canGoForward: false) }

    return .page(canGoBack: page.webView.canGoBack, canGoForward: page.webView.canGoForward)
  }

  /// Turns the selected tab into its address field, once a Viewer just shown is in its window.
  func focusAddress() {
    loadViewIfNeeded()
    Task { strip.beginEditing() }
  }

  func reloadFile() { content.file.reload() }

  /// The file's icon on the start page while that shows.
  private func cell(for url: URL) -> ViewerIconItem? { content.home.cell(for: ViewerItems.fileId(url)) }

  /// Shows the file's icon on the start page in Quick Look.
  func quickLook(_ url: URL) { content.home.quickLook(ViewerItems.fileId(url)) }

  /// Edits the file's name on its icon on the start page; with no icon showing there is nowhere to type it.
  func beginRename(_ url: URL) {
    guard let viewer, let cell = cell(for: url) else { return NSSound.beep() }

    cell.beginRename(url.lastPathComponent, settings: ViewerHome.settings) { [weak viewer] name in viewer?.fileActions.rename(url, to: name) }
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

  /// A page, a Markdown file or a code file shows.
  private var canFind: Bool {
    guard let viewer else { return false }

    return viewer.shownPage != nil || (viewer.selected?.kind == .file && content.file.canFind)
  }

  private func find(_ text: String, backwards: Bool) {
    guard !text.isEmpty else { return }
    guard let page = viewer?.shownPage else { return content.file.find(text, backwards: backwards) }

    let configuration = WKFindConfiguration()
    configuration.backwards = backwards

    page.webView.find(text, configuration: configuration) { result in
      if !result.matchFound { NSSound.beep() }
    }
  }

  private func closeFind() {
    findBar.isHidden = true
    focusContent()
  }

  /// The menu's find items open and drive the find bar.
  override func performTextFinderAction(_ sender: Any?) {
    guard canFind, let action = (sender as? NSMenuItem).flatMap({ NSTextFinder.Action(rawValue: $0.tag) }) else { return }

    switch action {
    case .showFindInterface:
      findBar.isHidden = false
      findBar.focus()
    case .nextMatch: find(findBar.text, backwards: false)
    case .previousMatch: find(findBar.text, backwards: true)
    case .hideFindInterface: closeFind()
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
    guard canFind, let action = NSTextFinder.Action(rawValue: menuItem.tag) else { return false }

    return [.showFindInterface, .nextMatch, .previousMatch, .hideFindInterface].contains(action)
  }
}

