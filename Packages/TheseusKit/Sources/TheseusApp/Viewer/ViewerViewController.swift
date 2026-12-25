import AppKit
import ConversationKit
import TabKit
import TheseusCore
import TheseusUI

/// The Viewer's view in the window's right panel: the selected page or file, or the start page. Its
/// tab strip sits in the window's toolbar with navigation, and clicking the selected tab edits its address, like Safari's. Find opens
/// AppKit's find bar: a file's text has its own, and a page's goes under the toolbar.
final class ViewerViewController: NSViewController, NSMenuItemValidation, @preconcurrency NSTextFinderBarContainer {
  weak var viewer: Viewer?
  /// The toolbar items of the window that holds the view.
  weak var toolbar: ViewerToolbar?
  /// Placed by the toolbar of the window that holds the view.
  let strip = TabStrip()
  private let fileSearch = AddressFileSearch()
  private let content = ViewerContent()
  var fileView: ViewerFileView { content.file }
  private let column = NSStackView()
  private let finder = NSTextFinder()
  /// What `finder` searches in the page showing. The finder does not retain its client, so it is cleared before the page goes.
  private weak var findClient: (any NSTextFinderClient)?
  private var findBarHeight: NSLayoutConstraint?
  /// A page scrolls under the toolbar, so the column starts at the top of the view unless the find bar shows.
  private lazy var columnUnderToolbar = column.topAnchor.constraint(equalTo: view.topAnchor)
  private lazy var columnBelowToolbar = column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor)
  private let services: AppServices

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerViewController is built in code") }

  override func loadView() {
    view = NSView()

    column.addArrangedSubview(content)
    column.orientation = .vertical
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)

    NSLayoutConstraint.activate([
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
      view.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      columnUnderToolbar,
      column.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      column.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      content.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])

    strip.allowsTearOff = false
    // What scrolls under the toolbar would show through the track's fill.
    strip.blursBehindTrack = true
    strip.editsSelectedTab = true
    strip.fieldPlaceholder = String(localized: .viewerAddress)
    strip.onAction = { [unowned self] action in viewer?.handle(action) }
    fileSearch.attach(to: strip, roots: { [unowned self] in
      guard let folder = viewer?.folder else { return [URL(filePath: NSHomeDirectory())] }

      return [folder] + services.workspace.addedFolders(for: folder)
    }) { [unowned self] url in
      viewer?.show(.file(url))
      focusContent()
    }
    strip.showsNewTab = false
    strip.closeToolTip = withShortcut(String(localized: .menuViewerCloseTab), #selector(Viewer.closeViewerTab(_:)))
    strip.prepareMenuItem = { item, action in
      if case .close = action { item.showMenuBarShortcut(of: #selector(Viewer.closeViewerTab(_:))) }
    }
    strip.titleFont = .systemFont(ofSize: NSFont.systemFontSize)
    strip.centersTabs = true
    strip.centeringView = view
    // Quick Look shows only from the start page; a tab already shows its file.
    strip.menuItems = { [unowned self] id in (viewer?.menuItems(for: id) ?? []).filter { $0.action != #selector(FileActions.quickLookFiles(_:)) } }
    content.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.menuItems = { [unowned self] in selectedMenuItems() }
    content.file.onChange = { [unowned self] url in viewer?.thumbnails.forget(url.path) }
    content.file.onDraftChange = { [unowned self] in
      guard let viewer else { return }

      strip.group = viewer.tabGroup
      refreshToolbar()
    }
    content.file.onDisplay = { [unowned self] in (parent as? ViewerPanel)?.refreshFileBar() }
    content.file.onOpenLink = { [unowned self] target, source, external in
      openFileLink(target, from: source, external: external)
    }
    finder.findBarContainer = self
    finder.isIncrementalSearchingEnabled = true
    finder.incrementalSearchingShouldDimContentView = true
    content.home.onChoose = { [unowned self] id in viewer?.present(id) }
    content.home.onServer = { [unowned self] name in viewer?.conversation.projectWindow.servers.activate(.server(name)) }
    content.home.menuForItem = { [unowned self] id in
      let menu = NSMenu()

      menu.items = viewer?.menuItems(for: id) ?? []
      return menu
    }
    content.home.menuForServer = { [unowned self] name in
      let menu = NSMenu()

      menu.items = viewer?.conversation.projectWindow.servers.items(for: .server(name)) ?? []
      return menu
    }
    content.home.onPin = { [unowned self] link in viewer?.conversation.projectWindow.open(link) }
    content.home.appletFolder = { [unowned self] item in viewer?.appletFolder(item) }
    content.home.menuForPin = { [unowned self] link in
      let menu = NSMenu()

      menu.items = viewer?.pinMenuItems(link) ?? []
      return menu
    }

    refresh()
  }

  func add(_ page: any ViewerTabPage) {
    loadViewIfNeeded()
    content.add(page)
  }

  func remove(_ page: any ViewerTabPage) {
    if let client = page.findClient, findClient === client { setFindClient(nil) }

    content.remove(page)
  }

  func stop() { content.file.stop() }

  /// Starts a swipe of what shows, with the start page under it when `toHome`.
  func beginSwipe(toHome: Bool) {
    guard let viewer else { return }

    content.beginSwipe(revealing: toHome ? .home(viewer.home, viewer.thumbnails) : nil)
  }

  func swipe(_ amount: CGFloat) { content.swipe(amount) }

  func endSwipe() { content.endSwipe() }

  private func openFileLink(_ target: String, from source: URL, external: Bool) {
    guard let link = URL(string: target) else { return NSSound.beep() }

    let resolved: ViewerLink

    switch link.scheme?.lowercased() {
    case "http", "https", "mailto":
      resolved = .address(link)
    case nil, "file":
      if target.hasPrefix("#") {
        guard external else { return NSSound.beep() }

        resolved = .file(source, place: nil)
      } else {
        guard let file = FilePaths.target(ofLink: link, in: source.deletingLastPathComponent()) else { return NSSound.beep() }

        resolved = .file(file, place: FilePaths.place(ofLink: link))
      }
    default:
      return NSSound.beep()
    }

    resolved.open(externally: external, show: { viewer?.show($0) }, missing: { _ in NSSound.beep() })
  }

  /// Brings the view in line with the Viewer: its tabs and what is selected, in the view and in its window's toolbar.
  func refresh() {
    guard isViewLoaded, let viewer else { return }

    let selected = viewer.selected
    let editorHadFocus = content.file.isEditing && view.window?.firstResponder === content.file.focusView

    strip.group = viewer.tabGroup
    content.show(showing(selected, in: viewer))

    if let revealing = viewer.revealing, revealing.id == selected?.id {
      viewer.revealing = nil
      content.file.reveal(revealing.place)
    }

    if findClient !== viewer.shown?.findClient { setFindClient(viewer.shown?.findClient) }

    if editorHadFocus, selected?.kind == .file, content.file.isEditing, view.window?.firstResponder !== content.file.focusView { focusContent() }

    refreshToolbar()
    (parent as? ViewerPanel)?.refreshFileBar()
  }

  /// The content lays itself out from the safe area, which AppKit changes without asking it to lay out again, as when the file bar
  /// above the panel shows or hides.
  func safeAreaChanged() {
    content.needsLayout = true
    content.file.needsLayout = true
  }

  func refreshHome() {
    guard isViewLoaded, let viewer else { return }

    content.home.show(viewer.home, thumbnails: viewer.thumbnails)
  }

  func refreshHomeThumbnails() {
    if viewer?.isOnScreen == true, isViewLoaded, !content.home.isHidden { content.home.refreshThumbnails() }
  }

  private func selectedMenuItems() -> [NSMenuItem] {
    (viewer.flatMap { viewer in viewer.selectedId.map(viewer.menuItems) } ?? []).filter { $0.action != #selector(FileActions.quickLookFiles(_:)) }
  }

  private func showing(_ selected: ViewerItem?, in viewer: Viewer) -> ViewerContent.Showing {
    guard let selected else { return .home(viewer.home, viewer.thumbnails) }

    if let url = selected.fileURL { return .file(url) }

    return viewer.shown.map { .page($0) } ?? .cold(selected)
  }

  func refreshNavigation() {
    guard let viewer, let toolbar, toolbar.controller === self else { return }

    let canGoBack = viewer.canGoBack
    let canGoForward = viewer.canGoForward
    let showsNavigation = canGoBack || canGoForward || (viewer.selectedId != nil && viewer.selected?.kind != .file)

    toolbar.content = showsNavigation ? .page(canGoBack: canGoBack, canGoForward: canGoForward) : .tabs
  }

  func refreshToolbar() {
    guard let viewer, let toolbar, toolbar.controller === self else { return }

    refreshNavigation()
    toolbar.markdownSource = viewer.selected?.kind == .file && fileView.canShowSource ? fileView.showsSource : nil
  }

  // MARK: File

  var showsMarkdownSource: Bool { fileView.showsSource }
  var canShowMarkdownSource: Bool { fileView.canShowSource }

  func toggleMarkdownSource() {
    fileView.toggleSource()
    refreshToolbar()
  }

  /// Turns the selected tab into its address field, once a Viewer just shown is in its window.
  func focusAddress() {
    loadViewIfNeeded()

    // The Viewer window takes the keyboard for the address; the panel's window already has it.
    if let window = view.window, window.windowController is ViewerWindow { window.makeKeyAndOrderFront(nil) }

    Task { strip.beginEditing() }
  }

  func reloadFile(discardingDraft: Bool = false) {
    content.file.reload(discardingDraft: discardingDraft)

    if discardingDraft, content.file.isEditing { focusContent() }
  }

  /// The file's icon on the start page while that shows.
  private func cell(for url: URL) -> ViewerIconItem? { content.home.cell(for: ViewerItems.fileId(url)) }

  /// Shows the file's icon on the start page in Quick Look.
  func quickLook(_ url: URL) { content.home.quickLook(ViewerItems.fileId(url)) }

  /// Edits the file's name on its icon on the start page, or in a sheet when no icon shows, such as from a file's tab.
  func beginRename(_ url: URL) {
    guard let viewer else { return }

    if let cell = cell(for: url) {
      return cell.beginRename(url.lastPathComponent, settings: content.home.settings) { [weak viewer] name in viewer?.fileActions.rename(url, to: name) }
    }

    guard let window = view.window else { return NSSound.beep() }

    let rename = String(localized: .filesRename)
    Task { [weak viewer] in
      guard let name = await askText(rename, initial: url.lastPathComponent, confirm: rename, on: window) else { return }

      viewer?.fileActions.rename(url, to: name)
    }
  }

  // MARK: Undo

  private var activeUndoStack: UndoManager? {
    if viewer?.selected?.kind == .file, content.file.isEditing, let responder = view.window?.firstResponder, responder === content.file.focusView {
      return responder.undoManager
    }

    return viewer?.fileActions.undoStack
  }

  /// Undoes the file commands of the Viewer's menu while the Viewer has the keyboard and nothing in it takes undo itself.
  @objc func undo(_ sender: Any?) { activeUndoStack?.undo() }

  @objc func redo(_ sender: Any?) { activeUndoStack?.redo() }

  /// Gives the keyboard to the page or file showing.
  func focusContent() {
    guard let viewer else { return }

    if let page = viewer.shown {
      view.window?.makeFirstResponder(page.focusView)
    } else if viewer.selected?.kind == .file {
      view.window?.makeFirstResponder(content.file.focusView)
    }
  }

  // MARK: Find

  /// The text of the file showing, which finds with its own bar.
  private var fileText: NSTextView? { viewer?.selected?.kind == .file ? content.file.focusView as? NSTextView : nil }

  /// Points the find bar at another page, closing it when no page with text to find shows.
  private func setFindClient(_ client: (any NSTextFinderClient)?) {
    if client == nil { finder.performAction(.hideFindInterface) }

    finder.cancelFindIndicator()
    finder.client = client
    findClient = client
    finder.noteClientStringWillChange()
  }

  var findBarView: NSView? {
    didSet {
      oldValue?.removeFromSuperview()
      findBarHeight = findBarView?.heightAnchor.constraint(equalToConstant: findBarView?.frame.height ?? 0)
      placeColumn()
    }
  }

  /// The finder reads a bar in the view tree as showing, so it is only added while visible.
  var isFindBarVisible: Bool {
    @objc(isFindBarVisible) get { findBarView?.superview != nil }
    @objc(setFindBarVisible:) set {
      guard let findBarView, newValue != isFindBarVisible else { return }

      if newValue {
        column.insertArrangedSubview(findBarView, at: 0)
        NSLayoutConstraint.activate([findBarView.widthAnchor.constraint(equalTo: column.widthAnchor), findBarHeight!])
      } else {
        findBarView.removeFromSuperview()
      }

      placeColumn()
    }
  }

  private func placeColumn() {
    let (off, on) = isFindBarVisible ? (columnUnderToolbar, columnBelowToolbar) : (columnBelowToolbar, columnUnderToolbar)
    off.isActive = false
    on.isActive = true
  }

  func findBarViewDidChangeHeight() { findBarHeight?.constant = findBarView?.frame.height ?? 0 }

  func contentView() -> NSView? { content }

  /// The menu's find items drive a page's find bar, and reach a file's text while something else in the Viewer has the keyboard.
  override func performTextFinderAction(_ sender: Any?) {
    if let fileText {
      view.window?.makeFirstResponder(fileText)
      return fileText.performTextFinderAction(sender)
    }

    guard findClient != nil, let action = (sender as? NSMenuItem).flatMap({ NSTextFinder.Action(rawValue: $0.tag) }) else { return }

    finder.performAction(action)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let undoStack = activeUndoStack, menuItem.action == #selector(undo(_:)) || menuItem.action == #selector(redo(_:)) {
      let isUndo = menuItem.action == #selector(undo(_:))

      menuItem.title = isUndo ? undoStack.undoMenuItemTitle : undoStack.redoMenuItemTitle
      return isUndo ? undoStack.canUndo : undoStack.canRedo
    }

    guard menuItem.action == #selector(performTextFinderAction(_:)) else { return true }
    if fileText != nil { return true }

    guard findClient != nil, let action = NSTextFinder.Action(rawValue: menuItem.tag) else { return false }

    return finder.validateAction(action)
  }
}

/// Pin and Add Bookmark act on the selected tab's file, artifact or web page; Pin is off for a page. The start page gives them nothing.
extension ViewerViewController: LinkSource {
  var selectedLinks: [ItemLink] {
    guard let viewer, let item = viewer.selected else { return [] }

    let host = viewer.conversation.projectWindow
    let runtime = services.applets
    let folder: URL?

    switch item.kind {
    case .file:
      return [.file(URL(filePath: item.address), project: host.project)]
    case .web:
      // A file page or a blank one has no address to keep.
      guard ["http", "https"].contains(URL(string: item.address)?.scheme) else { return [] }

      return [ItemLink(.page, project: host.project, key: item.address, title: item.label)]
    case .mod:
      return []
    case .applet:
      folder = MountAddress(item.address).flatMap(runtime.folder(for:))
    case .webArtifact:
      folder = URL(string: item.address)?.host().flatMap(services.localArtifacts.folder(id:))
    }

    return folder.map { [.artifact($0, project: host.project, title: runtime.name(of: $0))] } ?? []
  }
}

