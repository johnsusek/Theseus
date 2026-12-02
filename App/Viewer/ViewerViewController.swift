import AppKit

/// The Viewer's view, the same in the window's right panel and in its own window: the selected page or file over a grid of every item.
/// The window's toolbar holds its address, navigation and Find. Dragging the rule above the grid gives it more rows.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  /// The least height the page or file keeps while the grid grows.
  private static let contentMinHeight = 80.0

  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  private let content = ViewerContent()
  private let strip = ViewerStrip()
  private let stripRule = NSBox()
  private let divider = ViewerDivider()
  private var contentToStrip = NSLayoutConstraint()
  private var contentToBottom = NSLayoutConstraint()
  private var stripHeight = NSLayoutConstraint()
  private var dragStartHeight = 0.0

  override func loadView() {
    view = NSView()

    stripRule.boxType = .separator

    for subview in [content, stripRule, strip, divider] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    contentToStrip = content.bottomAnchor.constraint(equalTo: stripRule.topAnchor)
    contentToBottom = content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    stripHeight = strip.heightAnchor.constraint(equalToConstant: ViewerStrip.height)
    // A short Viewer takes rows from the grid before it squeezes the page.
    stripHeight.priority = .defaultHigh

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      content.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.contentMinHeight),
      content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      contentToStrip,
      stripRule.heightAnchor.constraint(equalToConstant: 1),
      stripRule.bottomAnchor.constraint(equalTo: strip.topAnchor),
      stripHeight,
      strip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      divider.centerYAnchor.constraint(equalTo: stripRule.centerYAnchor),
      divider.heightAnchor.constraint(equalToConstant: 7)
    ] + [content, stripRule, strip, divider].flatMap { [$0.leadingAnchor.constraint(equalTo: view.leadingAnchor), $0.trailingAnchor.constraint(equalTo: view.trailingAnchor)] })

    divider.onBegin = { [unowned self] in dragStartHeight = strip.frame.height }
    divider.onDrag = { [unowned self] rise in resizeStrip(to: dragStartHeight + rise) }
    content.onLoad = { [unowned self] in viewer?.selectedId.map { viewer?.present($0) } }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    content.file.onLink = { [unowned self] target in viewer?.show(target) }
    strip.onPresent = { [unowned self] id in viewer?.present(id) }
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

    let items = viewer.items
    let showsStrip = !items.isEmpty
    let selected = viewer.selected

    strip.isHidden = !showsStrip
    stripRule.isHidden = !showsStrip
    divider.isHidden = !showsStrip

    if stripHeight.constant != ViewerStrip.height { stripHeight.constant = ViewerStrip.height }

    swap(contentToStrip, contentToBottom, to: showsStrip)
    strip.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
    content.show(showing(selected, in: viewer))

    if let toolbar, toolbar.controller === self { toolbar.content = toolbarContent(selected, in: viewer) }

    if view.window?.windowController is ViewerWindowController { view.window?.title = selected?.label ?? String(localized: .viewerTitle) }
  }

  /// Activates `first` when `isFirst`, and `second` otherwise.
  private func swap(_ first: NSLayoutConstraint, _ second: NSLayoutConstraint, to isFirst: Bool) {
    guard first.isActive != isFirst || second.isActive == isFirst else { return }

    NSLayoutConstraint.deactivate([first, second])
    (isFirst ? first : second).isActive = true
  }

  /// Sizes the grid to the whole number of rows nearest `height`, leaving the page or file its least height.
  private func resizeStrip(to height: Double) {
    let most = strip.frame.height + content.frame.height - Self.contentMinHeight
    let rows = Int(((height - ViewerStrip.inset) / ViewerStrip.rowHeight).rounded())
    let fitting = Int(((most - ViewerStrip.inset) / ViewerStrip.rowHeight).rounded(.down))

    ViewerStrip.rows = max(1, min(rows, fitting))
    refresh()
  }

  private func selectedMenuItems() -> [NSMenuItem] { viewer.flatMap { viewer in viewer.selectedId.map(viewer.menuItems) } ?? [] }

  private func showing(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerContent.Showing {
    guard let selected else { return .nothing }

    if selected.kind == .file { return .file(URL(filePath: selected.address)) }

    if let page = viewer.shownPage { return .page(page) }

    return .still(selected, viewer.thumbnails.image(for: selected))
  }

  private func toolbarContent(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerToolbar.Content {
    guard let selected else { return .address }

    if selected.kind == .file { return .file(name: selected.label, path: selected.address, isMarkdown: ViewerFileView.isMarkdown(URL(filePath: selected.address))) }

    guard let page = viewer.shownPage else { return .page(address: selected.address, canGoBack: false, canGoForward: false, isLoading: false) }

    return .page(address: page.isBlank ? "" : page.url?.absoluteString ?? "", canGoBack: page.webView.canGoBack, canGoForward: page.webView.canGoForward, isLoading: page.webView.isLoading)
  }

  /// Puts the keyboard in the window's address field.
  func focusAddress() {
    loadViewIfNeeded()
    toolbar?.focusAddress()
  }

  func find(_ text: String, backwards: Bool) { content.file.find(text, backwards: backwards) }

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
    guard menuItem.action == #selector(performTextFinderAction(_:)) else { return true }
    guard findsInFile, let action = NSTextFinder.Action(rawValue: menuItem.tag) else { return false }

    return [.showFindInterface, .nextMatch, .previousMatch, .hideFindInterface].contains(action)
  }
}
