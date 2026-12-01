import AppKit

/// The Viewer's view, the same in the window's right panel and in its own window: the selected page or file over a grid of every item.
/// The bar over them shows when the user turns it on, and while its address or Find field is in use. Dragging the rule above the
/// grid gives it more rows.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  private static let showsBarKey = "ViewerShowsBar"
  /// The least height the page or file keeps while the grid grows.
  private static let contentMinHeight = 80.0

  weak var viewer: Viewer? { didSet { bar.viewer = viewer } }
  private let bar = ViewerBar()
  private let barRule = NSBox()
  private let content = ViewerContent()
  private let strip = ViewerStrip()
  private let stripRule = NSBox()
  private let divider = ViewerDivider()
  private var contentBelowBar = NSLayoutConstraint()
  private var contentAtTop = NSLayoutConstraint()
  private var contentToStrip = NSLayoutConstraint()
  private var contentToBottom = NSLayoutConstraint()
  private var stripHeight = NSLayoutConstraint()
  private var dragStartHeight = 0.0

  /// Whether every Viewer shows its bar, kept across launches.
  static var showsBar: Bool {
    get { UserDefaults.standard.bool(forKey: showsBarKey) }
    set {
      UserDefaults.standard.set(newValue, forKey: showsBarKey)
      NotificationCenter.default.post(name: Viewer.settingsChanged, object: nil)
    }
  }

  override func loadView() {
    view = NSView()

    for rule in [barRule, stripRule] { rule.boxType = .separator }

    for subview in [bar, barRule, content, stripRule, strip, divider] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    contentBelowBar = content.topAnchor.constraint(equalTo: barRule.bottomAnchor)
    contentAtTop = content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
    contentToStrip = content.bottomAnchor.constraint(equalTo: stripRule.topAnchor)
    contentToBottom = content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    stripHeight = strip.heightAnchor.constraint(equalToConstant: ViewerStrip.height)
    // A short Viewer takes rows from the grid before it squeezes the page.
    stripHeight.priority = .defaultHigh

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      content.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.contentMinHeight),
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      barRule.topAnchor.constraint(equalTo: bar.bottomAnchor),
      barRule.heightAnchor.constraint(equalToConstant: 1),
      contentToStrip,
      stripRule.heightAnchor.constraint(equalToConstant: 1),
      stripRule.bottomAnchor.constraint(equalTo: strip.topAnchor),
      stripHeight,
      strip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      divider.centerYAnchor.constraint(equalTo: stripRule.centerYAnchor),
      divider.heightAnchor.constraint(equalToConstant: 7)
    ] + [bar, barRule, content, stripRule, strip, divider].flatMap { [$0.leadingAnchor.constraint(equalTo: view.leadingAnchor), $0.trailingAnchor.constraint(equalTo: view.trailingAnchor)] })

    bar.onFind = { [unowned self] text, backwards in content.file.find(text, backwards: backwards) }
    bar.onCancel = { [unowned self] in
      refresh()
      focusContent()
    }
    bar.onEndEditing = { [unowned self] in refresh() }
    divider.onBegin = { [unowned self] in dragStartHeight = strip.frame.height }
    divider.onDrag = { [unowned self] rise in resizeStrip(to: dragStartHeight + rise) }
    content.onLoad = { [unowned self] in viewer?.selectedId.map { viewer?.present($0) } }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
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

  /// Brings the view in line with the Viewer: its items, what is selected and whether the bar shows.
  func refresh() {
    guard isViewLoaded, let viewer else { return }

    let items = viewer.items
    let showsStrip = !items.isEmpty
    let showsBar = Self.showsBar || bar.isEditing
    let selected = viewer.selected

    strip.isHidden = !showsStrip
    stripRule.isHidden = !showsStrip
    divider.isHidden = !showsStrip
    bar.isHidden = !showsBar
    barRule.isHidden = !showsBar

    if stripHeight.constant != ViewerStrip.height { stripHeight.constant = ViewerStrip.height }

    swap(contentToStrip, contentToBottom, to: showsStrip)
    swap(contentBelowBar, contentAtTop, to: showsBar)
    strip.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
    content.show(showing(selected, in: viewer))
    bar.show(barContent(selected, in: viewer))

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

  private func barContent(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerBar.Content {
    guard let selected else { return .address }

    if selected.kind == .file { return .file(name: selected.label, path: selected.address, isMarkdown: ViewerFileView.isMarkdown(URL(filePath: selected.address))) }

    guard let page = viewer.shownPage else { return .page(address: selected.address, canGoBack: false, canGoForward: false, isLoading: false) }

    return .page(address: page.isBlank ? "" : page.url?.absoluteString ?? "", canGoBack: page.webView.canGoBack, canGoForward: page.webView.canGoForward, isLoading: page.webView.isLoading)
  }

  /// Shows the bar, also while it is turned off, and puts the keyboard in its address field.
  func focusAddress() {
    loadViewIfNeeded()
    bar.isHidden = false
    bar.focusAddress()
    refresh()
  }

  /// Gives the keyboard to the page or file showing.
  private func focusContent() {
    guard let viewer else { return }

    if let page = viewer.shownPage { view.window?.makeFirstResponder(page.webView) } else if viewer.selected?.kind == .file { view.window?.makeFirstResponder(content.file.focusView) }
  }

  // MARK: Find

  private var findsInFile: Bool { viewer?.selected?.kind == .file && content.file.isMarkdown }

  /// WKWebView has no find bar of its own, so the menu's find items drive the field in the bar while a Markdown file shows. The bar
  /// shows for it while it is turned off.
  override func performTextFinderAction(_ sender: Any?) {
    guard findsInFile, let action = (sender as? NSMenuItem).flatMap({ NSTextFinder.Action(rawValue: $0.tag) }) else { return }

    switch action {
    case .showFindInterface:
      bar.isHidden = false
      _ = bar.focusFind()
      refresh()
    case .nextMatch: content.file.find(bar.findText, backwards: false)
    case .previousMatch: content.file.find(bar.findText, backwards: true)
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
