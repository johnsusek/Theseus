import AppKit

/// The Viewer's view, the same in the window's right panel and in its own window. Gallery is the bar, the selected page or file, and
/// the strip of every item along the bottom; Grid and List are indexes that fill the view under the bar. The button at the bottom
/// left picks between them, and in Grid a slider at the bottom right sizes the thumbnails.
final class ViewerViewController: NSViewController, NSMenuItemValidation {
  weak var viewer: Viewer? { didSet { bar.viewer = viewer } }
  private let bar = ViewerBar()
  private let content = ViewerContent()
  private let strip = ViewerStrip()
  private let grid = ViewerGrid()
  private let list = ViewerList()
  private let modeButton = panelButton(ViewerMode.gallery.symbol, String(localized: .viewerMode), target: nil, action: #selector(pickMode(_:)))
  private let sizeSlider = NSSlider(value: ViewerGrid.iconSize, minValue: ViewerGrid.iconSizes.lowerBound, maxValue: ViewerGrid.iconSizes.upperBound, target: nil, action: #selector(resizeIcons(_:)))
  private let stripRule = NSBox()
  private let indexRule = NSBox()
  private var contentToStrip = NSLayoutConstraint()
  private var contentToBottom = NSLayoutConstraint()
  private var stripHeight = NSLayoutConstraint()

  override func loadView() {
    let barRule = NSBox()

    view = NSView()
    modeButton.target = self
    modeButton.setAccessibilityLabel(String(localized: .viewerMode))
    sizeSlider.target = self
    sizeSlider.controlSize = .small
    sizeSlider.toolTip = String(localized: .viewerIconSize)
    sizeSlider.setAccessibilityLabel(String(localized: .viewerIconSize))

    for rule in [barRule, stripRule, indexRule] { rule.boxType = .separator }

    for subview in [bar, barRule, content, stripRule, strip, grid, list, indexRule, modeButton, sizeSlider] as [NSView] {
      subview.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(subview)
    }

    contentToStrip = content.bottomAnchor.constraint(equalTo: stripRule.topAnchor)
    contentToBottom = content.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    stripHeight = strip.heightAnchor.constraint(equalToConstant: ViewerStrip.height)

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      barRule.topAnchor.constraint(equalTo: bar.bottomAnchor),
      barRule.heightAnchor.constraint(equalToConstant: 1),
      content.topAnchor.constraint(equalTo: barRule.bottomAnchor),
      contentToStrip,
      stripRule.heightAnchor.constraint(equalToConstant: 1),
      stripRule.bottomAnchor.constraint(equalTo: strip.topAnchor),
      stripHeight,
      strip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      // The strip starts clear of the mode button.
      strip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 34),
      strip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      indexRule.heightAnchor.constraint(equalToConstant: 1),
      indexRule.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30),
      modeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
      modeButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
      sizeSlider.widthAnchor.constraint(equalToConstant: 96),
      sizeSlider.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
      sizeSlider.centerYAnchor.constraint(equalTo: modeButton.centerYAnchor)
    ] + [bar, barRule, content, stripRule, grid, list, indexRule].flatMap { [$0.leadingAnchor.constraint(equalTo: view.leadingAnchor), $0.trailingAnchor.constraint(equalTo: view.trailingAnchor)] }
      + [grid, list].flatMap { [$0.topAnchor.constraint(equalTo: barRule.bottomAnchor), $0.bottomAnchor.constraint(equalTo: indexRule.topAnchor)] })

    bar.onFind = { [unowned self] text, backwards in content.file.find(text, backwards: backwards) }
    bar.onCancel = { [unowned self] in
      refresh()
      focusContent()
    }
    content.onLoad = { [unowned self] in viewer?.selectedId.map { viewer?.present($0) } }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    strip.onPresent = { [unowned self] id in viewer?.present(id) }
    strip.menuForItem = { [unowned self] id in viewer?.menu(for: id) }

    grid.onPresent = { [unowned self] id in viewer?.present(id) }
    grid.onSelect = { [unowned self] id in viewer?.select(id) }
    grid.menuForItem = { [unowned self] id in viewer?.menu(for: id) }
    list.onPresent = { [unowned self] id in viewer?.present(id) }
    list.onSelect = { [unowned self] id in viewer?.select(id) }
    list.menuForItem = { [unowned self] id in viewer?.menu(for: id) }

    refresh()
  }

  func add(_ page: LivePage) {
    loadViewIfNeeded()
    content.add(page)
  }

  func remove(_ page: LivePage) { content.remove(page) }

  func stop() { content.file.stop() }

  /// Brings the view in line with the Viewer: its mode, its items and what is selected.
  func refresh() {
    guard isViewLoaded, let viewer else { return }

    let items = viewer.items
    let mode = items.isEmpty ? .gallery : ViewerMode.current
    let showsStrip = mode == .gallery && !items.isEmpty
    let selected = viewer.selected
    let isAttached = view.window?.windowController is ProjectWindowController

    content.isHidden = mode != .gallery
    strip.isHidden = !showsStrip
    stripRule.isHidden = !showsStrip
    grid.isHidden = mode != .grid
    list.isHidden = mode != .list
    indexRule.isHidden = mode == .gallery
    modeButton.isHidden = items.isEmpty
    sizeSlider.isHidden = mode != .grid
    sizeSlider.doubleValue = ViewerGrid.iconSize
    modeButton.image = NSImage(systemSymbolName: ViewerMode.current.symbol, accessibilityDescription: String(localized: .viewerMode))

    if stripHeight.constant != ViewerStrip.height { stripHeight.constant = ViewerStrip.height }

    if contentToStrip.isActive != showsStrip {
      NSLayoutConstraint.deactivate([contentToStrip, contentToBottom])
      (showsStrip ? contentToStrip : contentToBottom).isActive = true
    }

    switch mode {
    case .gallery:
      strip.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
      content.show(showing(selected, in: viewer))
      bar.show(barContent(selected, in: viewer), isAttached: isAttached)
    case .grid:
      grid.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
      bar.show(.address, isAttached: isAttached)
    case .list:
      list.show(items, selected: viewer.selectedId, thumbnails: viewer.thumbnails)
      bar.show(.address, isAttached: isAttached)
    }

    if !isAttached { view.window?.title = selected?.label ?? String(localized: .viewerTitle) }
  }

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

  @objc private func pickMode(_ sender: NSButton) {
    let menu = NSMenu()

    for mode in ViewerMode.allCases {
      let item = NSMenuItem(title: String(localized: mode.title), action: #selector(Viewer.pickViewerMode(_:)), keyEquivalent: "")

      item.target = viewer
      item.tag = mode.rawValue
      item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
      menu.addItem(item)
    }

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
  }

  @objc private func resizeIcons(_ sender: NSSlider) {
    ViewerGrid.iconSize = sender.doubleValue.rounded()
    refresh()
  }

  func focusAddress() {
    loadViewIfNeeded()
    bar.focusAddress()
  }

  /// Gives the keyboard to the page or file showing, or to the index.
  private func focusContent() {
    guard let viewer else { return }

    switch viewer.items.isEmpty ? .gallery : ViewerMode.current {
    case .gallery:
      if let page = viewer.shownPage { view.window?.makeFirstResponder(page.webView) } else if viewer.selected?.kind == .file { view.window?.makeFirstResponder(content.file.focusView) }
    case .grid:
      view.window?.makeFirstResponder(grid.collection)
    case .list:
      view.window?.makeFirstResponder(list.table)
    }
  }

  // MARK: Find

  private var findsInFile: Bool { viewer?.selected?.kind == .file && !content.isHidden && content.file.isMarkdown }

  /// WKWebView has no find bar of its own, so the menu's find items drive the field in the bar while a Markdown file shows.
  override func performTextFinderAction(_ sender: Any?) {
    guard findsInFile, let action = (sender as? NSMenuItem).flatMap({ NSTextFinder.Action(rawValue: $0.tag) }) else { return }

    switch action {
    case .showFindInterface: _ = bar.focusFind()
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
