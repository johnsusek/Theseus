import AppKit
import FolderKit
import TabKit

/// The Viewer's view, the same in the window's right panel and in its own window: the tab strip over the selected page or file, or
/// over the start page. The window's toolbar holds its address, navigation and Find.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  private let strip = TabStrip()
  private let content = ViewerContent()
  private let quickLooker = FolderQuickLookController()

  override func loadView() {
    view = NSView()

    for subview in [strip, content] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      strip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      strip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
      strip.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
      content.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 4),
      content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])

    strip.minimumTabWidth = 100
    strip.allowsTearOff = false
    strip.onAction = { [unowned self] action in viewer?.handle(action) }
    strip.onNewTab = { [unowned self] in viewer?.newTab() }
    strip.menuItems = { [unowned self] id in viewer?.menuItems(for: id) ?? [] }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    content.file.onLink = { [unowned self] target in viewer?.show(target) }
    content.home.onChoose = { [unowned self] id in viewer?.present(id) }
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

    if let toolbar, toolbar.controller === self { toolbar.content = toolbarContent(selected, in: viewer) }

    if view.window?.windowController is ViewerWindowController { view.window?.title = selected?.label ?? String(localized: .viewerTitle) }
  }

  private func selectedMenuItems() -> [NSMenuItem] { viewer.flatMap { viewer in viewer.selectedId.map(viewer.menuItems) } ?? [] }

  private func showing(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerContent.Showing {
    guard let selected else { return .home(viewer.kept, viewer.thumbnails) }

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

  /// The file's icon on the start page while that shows.
  private func cell(for url: URL) -> ViewerIconItem? { content.home.cell(for: ViewerItems.fileId(url)) }

  /// Shows Quick Look over the file's icon on the start page, or over the Viewer when that does not show.
  func quickLook(_ url: URL) {
    guard let cell = cell(for: url) else { return quickLooker.show(url: url, relativeTo: view.bounds, of: view) }

    quickLooker.show(url: url, relativeTo: cell.view.bounds, of: cell.view)
  }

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

