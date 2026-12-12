import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TabKit
import TheseusCore
import WebKit

/// A conversation's Viewer: its tabs, what the conversation keeps for the start page, and the few pages that are loaded. A tab whose
/// page has gone cold keeps its place and loads again when it is selected.
@MainActor
final class Viewer: NSObject {
  var tabs = ViewerTabs()
  private var keptItems: [ViewerItem] = []
  private var keptNeedsUpdate = true
  private var images: [ViewerImage] = []
  private var imagesNeedUpdate = true
  /// The pages loaded now, which Claude's browser tools call tabs.
  private(set) var pages: [LivePage] = []
  let thumbnails = ViewerThumbnails()
  /// The file browser's commands, for the file showing.
  let fileActions = FileActions()
  let viewController = ViewerViewController()
  /// The off-screen window that holds the view while the conversation's window does not.
  var shelf: NSWindow?
  unowned let conversation: ConversationController
  private let store: ViewerStore
  private var sessionId: String?
  private var followedRevision: Int?
  /// The SendUserFile calls already seen, so only one that finishes later opens its files; nil until the conversation first loads.
  private var sentCalls: Set<String>?
  private var opened: [ViewerEntry] = []
  /// Where each tab's page or file last was, which a cold page loads again and Reopen Closed Tab opens.
  private var places: [String: ViewerEntry] = [:]
  /// Tabs brought back from the saved state that have not loaded yet. One whose server no longer answers closes instead.
  private var restoredTabs: Set<String> = []
  /// The live pages a tool used in the running turn.
  private var driven: Set<String> = []
  private var pageCount = 0
  private var uses = 0
  /// The view has a window: the conversation's, or the off-screen one.
  var isPlaced = false
  private(set) var isClosed = false

  /// The line a file link asked for, scrolled to once its file shows.
  var revealing: (id: String, line: Int)?
  /// The selected tab's id, nil while the start page is selected.
  var selectedId: String? { tabs.isHomeSelected ? nil : tabs.selection }
  var selected: ViewerItem? { selectedId.flatMap(item) }
  /// The selected tab's live page, which the tools call the tab in front.
  var shownPage: LivePage? { selectedId.flatMap(livePage) }
  var folder: URL { conversation.folder }

  init(conversation: ConversationController, store: ViewerStore) {
    self.conversation = conversation
    self.store = store
    super.init()
    viewController.viewer = self
    thumbnails.onChange = { [unowned self] in viewController.refreshHomeThumbnails() }
    fileActions.window = { [unowned self] in viewController.view.window }
    fileActions.selection = { [unowned self] in selected.flatMap { $0.kind == .file ? [URL(filePath: $0.address)] : nil } ?? [] }
    fileActions.quickLook = { [unowned self] urls in urls.first.map(viewController.quickLook) }
    fileActions.beginRename = { [unowned self] url in viewController.beginRename(url) }
    // A new folder has nothing to show.
    fileActions.onPlace = { [unowned self] url, source in if let source { showRenamed(url, from: source) } }
    fileActions.revealInSidebar = { [unowned self] url in conversation.host.revealInSidebar(url) }
    fileActions.sidebarHolds = { [unowned self] url in conversation.host.files?.holds(url) == true }
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: ViewerStore.pinsChanged, object: store)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshHome), name: ViewerStore.tabsChanged, object: store)
    NotificationCenter.default.addObserver(self, selector: #selector(sidebarListChanged), name: SessionSidebar.listChanged, object: nil)
    syncPins()

    // A project with pinned tabs opens on the first of them instead of the start page.
    if let first = store.pinned(in: conversation.project).first {
      tabs.group.close(ViewerTabs.homeId)
      tabs.group.select(first.id)
    }

    keepCurrent(self) { viewer in
      _ = viewer.servers
      viewer.refreshHome()
    }
  }

  /// What the start page lists.
  var home: ViewerHomeContent {
    if imagesNeedUpdate, let session = conversation.session, session.id == sessionId {
      images = ViewerItems.images(in: session.transcript)
      imagesNeedUpdate = false
    }

    return ViewerHomeContent(kept: kept, servers: servers, elsewhere: elsewhere, images: images)
  }

  /// What the transcript showed and what the user opened, resolved when the start page or an item needs it.
  private var kept: [ViewerItem] {
    if keptNeedsUpdate, let session = conversation.session, session.id == sessionId {
      keptItems = ViewerItems.kept(in: session.transcript, opened: opened, folder: folder)
      keptNeedsUpdate = false
    }

    return keptItems
  }

  /// The servers of the project the window shows, in launch.json's order, then running servers whose configuration was renamed or
  /// removed.
  var servers: [ViewerServer] {
    let servers = conversation.host.servers
    let configured = servers.offer.configurations.map { configuration in
      guard let server = servers.server(named: configuration.name), server.isRunning else { return ViewerServer(name: configuration.name, address: configuration.address, isRunning: false) }

      return ViewerServer(name: server.name, address: server.url.absoluteString, isRunning: true)
    }
    let orphans = servers.latest.filter { server in server.isRunning && !configured.contains { $0.name == server.name } }

    return configured + orphans.map { ViewerServer(name: $0.name, address: $0.url.absoluteString, isRunning: true) }
  }

  /// The tabs open in the other conversations the window's sidebar lists that are not open here, the most recently active conversation's first.
  var elsewhere: [ViewerItem] {
    let others = conversation.host.sidebar.listedSessions.filter { $0.id != sessionId }.sorted { $0.lastActive > $1.lastActive }
    let entries: [ViewerEntry] = others.flatMap { store[$0.id]?.tabs ?? [] }
    var seen = Set(tabs.group.items.map(\.id))

    return entries.compactMap { entry -> ViewerItem? in
      guard entry.id != ViewerTabs.homeId, !entry.address.isEmpty, seen.insert(entry.id).inserted else { return nil }

      return ViewerItem(id: entry.id, kind: ViewerItems.kind(of: entry.id), origin: .elsewhere, address: entry.address, title: entry.title)
    }
  }

  /// Shows what the start page lists now, while it is selected.
  @objc private func refreshHome() {
    if isOnScreen, tabs.isHomeSelected { viewController.refreshHome() }
  }

  @objc private func sidebarListChanged(_ notification: Notification) {
    if notification.object as AnyObject? === conversation.host.sidebar { refreshHome() }
  }

  /// A pinned page that is cold here follows where another Viewer left it, so this Viewer's next save does not put the old address back.
  @objc private func pinsChanged() {
    let pinned = store.pinned(in: conversation.project)
    let hasMoved = pinned.contains { livePage(for: $0.id) == nil && places[$0.id] != $0 }
    guard hasMoved || tabs.group.items.filter(\.isPinned).map(\.id) != pinned.map(\.id) else { return }

    syncPins()
    update()
  }

  /// Opens the project's pinned tabs at the front in their order and closes pinned tabs that were unpinned or closed in another Viewer.
  private func syncPins() {
    let pinned = store.pinned(in: conversation.project)
    let ids = pinned.map(\.id)

    for tab in tabs.group.items where tab.isPinned && !ids.contains(tab.id) {
      if dirtyFileDraftURL(for: tab.id) != nil {
        tabs.group.setPinned(false, for: tab.id)
      } else {
        tabs.discard(tab.id)
        releaseTabContents(tab.id)
      }
    }

    for (index, entry) in pinned.enumerated() {
      places[entry.id] = entry

      if !tabs.contains(entry.id) { tabs.group.open(tabItem(entry.id, pinned: true), selecting: false) }

      tabs.group.setPinned(true, for: entry.id)
      tabs.group.move(entry.id, to: index)
    }
  }

  /// Brings the tabs' titles, the saved state and the view in line.
  func refresh() {
    for tab in tabs.group.items where tab.id != ViewerTabs.homeId {
      guard let item = item(tab.id) else { continue }

      if tab.title != title(of: item) { tabs.group.setTitle(title(of: item), for: tab.id) }

      if tab.toolTip != item.address { tabs.group.setToolTip(item.address, for: tab.id) }

      if tab.fieldText != item.address { tabs.group.setFieldText(item.address, for: tab.id) }
    }

    updateFileDraftIndicators()
    save()
    viewController.refresh()
  }

  func livePage(for id: String) -> LivePage? { pages.filter { $0.itemId == id }.max { $0.lastUsed < $1.lastUsed } }

  /// A tab's or the start page's item: one the conversation keeps, where its tab last was, or that place alone.
  func item(_ id: String) -> ViewerItem? {
    let place = places[id]

    guard var item = kept.first(where: { $0.id == id }) else {
      return place.map { ViewerItem(id: id, kind: ViewerItems.kind(of: id), origin: .browser, address: $0.address, title: $0.title) } ?? elsewhere.first { $0.id == id }
    }

    if let place, !place.address.isEmpty {
      item.address = place.address
      item.title = place.title
    }

    return item
  }

  private func title(of item: ViewerItem) -> String { item.label.isEmpty ? String(localized: .viewerUntitled) : item.label }

  private func tabItem(_ id: String, pinned: Bool = false) -> TabItem {
    let buttons = [TabButton(id: "reload", symbol: "arrow.clockwise", label: String(localized: .viewerTabReload))]

    guard let item = item(id) else { return TabItem(id: id, title: String(localized: .viewerUntitled), icon: .symbol("globe"), buttons: buttons, isPinned: pinned) }

    let icon: TabItem.Icon = item.kind == .file ? .image(NSWorkspace.shared.icon(forFile: item.address)) : .symbol("globe")

    return TabItem(id: id, title: title(of: item), icon: icon, toolTip: item.address, fieldText: item.address, buttons: buttons, isPinned: pinned)
  }

  // MARK: Session

  /// Takes the conversation's state whenever it changes. A turn's end frees the pages its tools used.
  func follow(_ session: Session, isBusy: Bool) {
    let changedSession = session.id != sessionId
    let needsUpdate = changedSession || session.transcriptRevision != followedRevision

    if needsUpdate {
      followedRevision = session.transcriptRevision
      keptNeedsUpdate = true
      imagesNeedUpdate = true
    }

    if changedSession { adopt(session.id) }

    if !isBusy { finishDriving() }

    guard needsUpdate else { return }

    if changedSession || tabs.group.items.contains(where: { $0.id != ViewerTabs.homeId && places[$0.id] == nil }) { update() }

    let sends = session.transcript.toolCalls.filter { $0.name == ViewerItems.sendFileToolName && $0.status == .completed }
    let fresh = sentCalls.map { seen in sends.filter { !seen.contains($0.id) } } ?? []
    sentCalls = Set(sends.map(\.id))

    for call in fresh {
      for file in SentFileShowing.files(of: call, in: folder) {
        if case .viewer(let target) = file.showing { show(target) }
      }
    }

    refreshHome()
  }

  func finishDriving() {
    guard !driven.isEmpty else { return }

    driven = []
    coolSpares()
  }

  func suspend() { followedRevision = nil }

  /// Brings back the session's saved tabs. What was opened before the session had an id, or under a session that started over, comes
  /// along.
  private func adopt(_ id: String) {
    let state = store[id]

    if let sessionId { store[sessionId] = nil }

    sessionId = id
    opened = (state?.opened ?? []) + opened.filter { entry in state?.opened.contains { $0.id == entry.id } != true }
    sentCalls = nil

    if let state, [[], [ViewerTabs.homeId]].contains(tabs.group.items.filter({ !$0.isPinned }).map(\.id)) {
      var group = TabGroup()

      for entry in state.tabs where entry.id != ViewerTabs.homeId { places[entry.id] = entry }

      restoredTabs = Set(state.tabs.map(\.id))

      for entry in state.tabs {
        let item = entry.id == ViewerTabs.homeId ? ViewerTabs.homeItem : tabItem(entry.id)

        group.open(item, selecting: false)
      }

      tabs.group = group
      syncPins()

      if let selection = state.selection { tabs.group.select(selection) }

      if tabs.group.items.isEmpty { tabs.openHome() }
    }

    save()
  }

  /// Saves the pinned tabs for the project's Viewers, and the session's other tabs with what was opened. A blank page's tab is not kept.
  private func save() {
    let open = tabs.group.items.filter { $0.id == ViewerTabs.homeId || item($0.id)?.address.isEmpty == false }
    let entry = { (tab: TabItem) in self.item(tab.id)?.entry ?? ViewerEntry(id: tab.id, address: "") }

    store.setPinned(open.filter(\.isPinned).map(entry), in: conversation.project)

    guard let sessionId else { return }

    store[sessionId] = ViewerState(opened: opened, tabs: open.filter { !$0.isPinned }.map(entry), selection: tabs.selection)
  }

  /// A Viewer on screen loads the cold page it has selected, such as the one a relaunch brings back.
  func update() {
    guard !isClosed else { return }

    if isOnScreen, let selected, selected.kind == .page, shownPage == nil { return present(selected.id) }

    refresh()
  }

  // MARK: Tabs

  /// Selects a tab, opening one when the item has none, loads its page when that has gone cold, and selects its file in the files
  /// sidebar of a conversation on screen. A folder opens in the Finder instead.
  func present(_ id: String) {
    guard id != ViewerTabs.homeId else {
      tabs.openHome()
      return refresh()
    }
    guard let item = item(id) else { return }

    if item.kind == .file, (try? URL(filePath: item.address).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
      NSWorkspace.shared.open(URL(filePath: item.address))
      return
    }

    // Files and tabs from other conversations keep their place when they open here.
    if item.kind == .file || item.origin == .elsewhere { places[id] = item.entry }

    if tabs.contains(id) { tabs.group.select(id) } else { tabs.open(tabItem(id)) }

    if item.kind == .page { use(livePage(for: id) ?? revive(item)) }

    let file = item.kind == .file ? URL(filePath: item.address) : URL(string: item.address).flatMap { $0.isFileURL ? $0 : nil }

    if let file, conversation.isShown { conversation.host.files?.reveal(file) }

    coolSpares()
    refresh()
  }

  /// Applies what the user did in the tab strip. A tab that leaves takes its pages with it.
  func handle(_ action: TabAction) {
    if case .select(let id) = action { return present(id) }

    if case .submit(let id, let text) = action {
      // A file's own path, submitted unchanged, would load the file as a page.
      if item(id)?.kind != .file || text != item(id)?.address { openTyped(text) }

      return viewController.focusContent()
    }

    if case .button(let id, "reload") = action { return reload(id) }

    change { $0.apply(action) }
  }

  /// Changes the tabs, first asking about unsaved files in the tabs the change closes. When it asks, it returns the task that resolves
  /// to whether the change went ahead.
  @discardableResult
  func change(_ mutate: @escaping (inout ViewerTabs) -> Void) -> Task<Bool, Never>? {
    var next = tabs
    mutate(&next)
    let removing = tabs.group.items.map(\.id).filter { !next.contains($0) }
    let drafts = dirtyFileDraftURLs(for: removing)
    guard !drafts.isEmpty else {
      applyTabs(next)
      return nil
    }

    return Task { [weak self] in
      guard let self, await viewController.confirmClosingFileDrafts(drafts, in: conversation.window), !isClosed else { return false }

      var updated = tabs
      mutate(&updated)
      let removesNewTabs = tabs.group.items.contains { !updated.contains($0.id) && !removing.contains($0.id) }

      if removesNewTabs {
        // A page can open while the sheet is up. Limit the close to the tabs that were there when it appeared.
        let confirmed = removing.filter { !updated.contains($0) }
        updated = tabs

        for id in confirmed { updated.close(id) }
      }

      applyTabs(updated)
      return true
    }
  }

  private func applyTabs(_ next: ViewerTabs) {
    let removed = tabs.group.items.map(\.id).filter { !next.contains($0) }
    tabs = next

    for id in removed { releaseTabContents(id) }

    update()
  }

  private func releaseTabContents(_ id: String) {
    if let url = dirtyFileDraftURL(for: id) ?? fileURL(for: id) { viewController.closeFileDraft(at: url) }

    closePages(of: id)
  }

  /// Reloads a tab's live page, or its file when that shows. A cold page loads when shown, and a file is read again when shown.
  func reload(_ id: String) {
    if let webView = livePage(for: id)?.webView {
      webView.reload()
      return
    }

    guard id == selectedId else { return }
    guard item(id)?.kind == .file else { return present(id) }
    guard let draft = dirtyFileDraftURL(for: id) else { return viewController.reloadFile() }

    Task { [weak self] in
      guard let self, await viewController.confirmReloadingFile(draft, in: conversation.window), !isClosed, id == selectedId else { return }

      viewController.reloadFile(discardingDraft: true)
    }
  }

  /// Selects the next or previous tab, around the ends.
  func step(_ offset: Int) {
    tabs.group.cycle(offset)

    if let selection = tabs.selection { present(selection) }
  }

  func closeTab(_ id: String) {
    guard tabs.contains(id) else {
      closePages(of: id)
      return update()
    }

    handle(.close(id))
  }

  @objc func reopenClosedViewerTab(_ sender: Any?) {
    guard let id = tabs.popClosed() else { return NSSound.beep() }

    tabs.open(tabItem(id))
    present(id)
  }

  /// Opens the start page with the keyboard in the address field, where an address typed loads in its place.
  @objc func newViewerTab(_ sender: Any?) {
    tabs.openHome()
    show()
    refresh()
    viewController.focusAddress()
  }

  private func closePages(of id: String) {
    for page in pages where page.itemId == id {
      viewController.remove(page)
      driven.remove(page.id)
    }

    pages.removeAll { $0.itemId == id }
  }

  // MARK: File drafts

  var hasUnsavedFileDrafts: Bool { !viewController.dirtyFileDraftURLs.isEmpty }

  func confirmClosingFileDrafts(in window: NSWindow?) async -> Bool {
    await viewController.confirmClosingFileDrafts(viewController.dirtyFileDraftURLs, in: window)
  }

  private func fileURL(for id: String) -> URL? {
    guard let item = item(id), item.kind == .file else { return nil }

    return URL(filePath: item.address)
  }

  func dirtyFileDraftURL(for id: String) -> URL? {
    matchingDraft(in: viewController.dirtyFileDraftURLs, for: id)
  }

  private func dirtyFileDraftURLs(for ids: [String]) -> [URL] {
    let drafts = viewController.dirtyFileDraftURLs
    return ids.compactMap { matchingDraft(in: drafts, for: $0) }
  }

  private func matchingDraft(in drafts: [URL], for id: String) -> URL? {
    guard !drafts.isEmpty, let url = fileURL(for: id) else { return nil }

    return drafts.first { $0.path == url.path || $0.standardizedFileURL == url.standardizedFileURL }
  }

  func updateFileDraftIndicators() {
    let drafts = viewController.dirtyFileDraftURLs

    for tab in tabs.group.items {
      let edited = matchingDraft(in: drafts, for: tab.id) != nil

      if tab.isEdited != edited { tabs.group.setEdited(edited, for: tab.id) }
    }
  }

  // MARK: Showing

  /// Shows a page or a file and brings the Viewer on screen, without taking the keyboard. What the user opens is kept.
  func show(_ target: ViewerTarget) {
    switch target {
    case .page(let address):
      guard let url = BrowserAddress.url(from: address, in: folder) else { return NSSound.beep() }

      open(url, reloads: false)
    case .file(let url, let line):
      let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)
      revealing = line.map { (entry.id, $0) }

      if !tabs.contains(entry.id) { places[entry.id] = entry }

      keep(entry)
      tabs.open(tabItem(entry.id))
      present(entry.id)
    }

    show()
  }

  /// Loads what was typed in the address field.
  func openTyped(_ text: String) {
    guard let url = BrowserAddress.url(from: text, in: folder) else { return NSSound.beep() }

    open(url, reloads: true)
  }

  /// Loads `url` for the user where its site already shows, in the blank page showing or in a new page, and selects it. The page it
  /// lands on is kept.
  private func open(_ url: URL, reloads: Bool) {
    let page = page(showing: url, isUsers: true)

    if reloads || page.url != url {
      page.opensForUser = true
      load(url, in: page)
    } else {
      keep(page)
    }

    bring(page)
  }

  /// Keeps a page or file the user opened.
  private func keep(_ entry: ViewerEntry) {
    guard !kept.contains(where: { $0.id == entry.id }) else { return }

    opened.append(entry)
    keptItems.append(ViewerItem(id: entry.id, kind: ViewerItems.kind(of: entry.id), origin: .opened, address: entry.address, title: entry.title))
  }

  private func keep(_ page: LivePage) {
    guard let url = page.url, ViewerItems.pageId(url) == page.itemId else { return }

    keep(ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title))
  }

  /// Shows a file the start page renamed under its new name. What the user opened and the file's tab go there with it; what the
  /// transcript showed stays under the old path.
  private func showRenamed(_ url: URL, from source: URL) {
    let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)

    // A path under /private gets a different id once its file is gone, so the old item is found by the path it showed.
    if let old = kept.first(where: { $0.kind == .file && item($0.id)?.address == source.path })?.id, dirtyFileDraftURL(for: old) == nil {
      viewController.closeFileDraft(at: source)
      places[entry.id] = entry
      ViewerItems.rename(old, to: entry, opened: &opened, kept: &keptItems)

      if tabs.contains(old) { tabs.rename(old, to: tabItem(entry.id)) }
    }

    show(.file(url))
  }

  // MARK: Live pages

  private func makePage(itemId: String?, isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    pageCount += 1
    let page = LivePage(id: String(pageCount), viewer: self, itemId: itemId, configuration: configuration)

    page.isUsers = isUsers

    // A page needs a window to have a size, also while nobody looks.
    if !isPlaced {
      isPlaced = true
      place()
    }

    pages.append(page)
    viewController.add(page)
    use(page)
    return page
  }

  private func use(_ page: LivePage) {
    uses += 1
    page.lastUsed = uses
  }

  /// Loads a cold tab's page again where it last was.
  private func revive(_ item: ViewerItem) -> LivePage {
    let page = makePage(itemId: item.id, isUsers: item.origin == .opened)

    if let url = URL(string: item.address) { page.load(url, readAccess: folder) }

    return page
  }

  /// A new blank page in a selected tab. `configuration` comes from WebKit when a page opens a window.
  @discardableResult
  func openPage(isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    let page = makePage(itemId: nil, isUsers: isUsers, configuration: configuration)

    bring(page)
    return page
  }

  /// Selects a live page's tab, opening one for it, and shows the page.
  func bring(_ page: LivePage) {
    use(page)

    if item(page.itemId) == nil { places[page.itemId] = ViewerEntry(id: page.itemId, address: page.isBlank ? "" : page.url?.absoluteString ?? "", title: page.title) }

    present(page.itemId)
  }

  /// The page a tool names by its tab id, or the one showing.
  func page(_ id: String?) throws -> LivePage {
    guard let id else {
      guard let shownPage else { throw ToolFailure("No tab is in front; navigate or tabs_create opens one, and tabs_context lists the others.") }
      return shownPage
    }

    guard let page = pages.first(where: { $0.id == id }) else { throw ToolFailure("No tab has id \(id); tabs_context lists them.") }

    return page
  }

  /// The page to load `url` in: the live page of its site, a new page under the site's item, the blank page showing, or a new page.
  func page(showing url: URL, isUsers: Bool) -> LivePage {
    if let id = ViewerItems.pageId(url) {
      if let page = livePage(for: id) { return page }

      if item(id) != nil { return makePage(itemId: id, isUsers: isUsers) }
    }

    return shownPage.flatMap { $0.isBlank ? $0 : nil } ?? makePage(itemId: nil, isUsers: isUsers)
  }

  /// A tool is using the page, which keeps it live until the turn ends. A page in the background marks its tab.
  func drive(_ page: LivePage) {
    driven.insert(page.id)
    use(page)

    guard page !== shownPage, tabs.group.items.contains(where: { $0.id == page.itemId && !$0.hasActivity }) else { return }

    tabs.group.setActivity(true, for: page.itemId)
    refresh()
  }

  /// Loads an address or a file path in a page.
  func load(_ address: String, in page: LivePage) throws {
    guard let url = BrowserAddress.url(from: address, in: folder) else { throw ToolFailure("\(address) is not an address.") }

    load(url, in: page)
  }

  private func load(_ url: URL, in page: LivePage) {
    // A blank page takes its place under the site it is loading at once.
    if page.isBlank, let id = ViewerItems.pageId(url) { move(page, to: id, address: url.absoluteString) }

    page.load(url, readAccess: folder)
    refresh()
  }

  /// Moves a page to another site's item, and its tab with it.
  private func move(_ page: LivePage, to id: String, address: String) {
    guard id != page.itemId else { return }

    let old = page.itemId

    page.itemId = id

    if item(id) == nil { places[id] = ViewerEntry(id: id, address: address, title: page.title) }

    if tabs.contains(old) { tabs.rename(old, to: tabItem(id)) }
  }

  /// A live page's title, address or loading changed.
  func pageChanged(_ page: LivePage) {
    guard pages.contains(where: { $0 === page }) else { return }

    remember(page)
    refresh()
  }

  /// A live page finished a load, which says which site it is on from here. A page the user asked for is kept, and the item gets a
  /// new picture once the page has drawn.
  func pageLoaded(_ page: LivePage, isFailure: Bool) {
    guard pages.contains(where: { $0 === page }) else { return }

    if restoredTabs.remove(page.itemId) != nil, isFailure, page.cannotConnect, tabs.contains(page.itemId) { return closeTab(page.itemId) }

    move(page, to: page.url.flatMap(ViewerItems.pageId) ?? page.blankItemId, address: page.url?.absoluteString ?? "")

    if !isFailure {
      remember(page)

      if page.opensForUser { keep(page) }

      Task {
        try? await Task.sleep(for: .milliseconds(600))
        guard pages.contains(where: { $0 === page }), !page.webView.isLoading, let image = await page.snapshot() else { return }

        thumbnails.setSnapshot(image, for: page.itemId)
      }
    }

    page.opensForUser = false
    refresh()
  }

  /// Keeps where a page is under its item, for when the page has gone cold, and with what the user opened.
  private func remember(_ page: LivePage) {
    guard !page.showsFailure, let url = page.url, ViewerItems.pageId(url) == page.itemId else { return }

    places[page.itemId] = ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title)

    guard let place = opened.firstIndex(where: { $0.id == page.itemId }) else { return }

    opened[place].address = url.absoluteString
    opened[place].title = page.title
  }

  /// Lets go of the least recently used pages beyond the few that stay live.
  private func coolSpares() {
    let live = pages.map { ViewerCooling.Page(id: $0.id, lastUsed: $0.lastUsed) }

    for id in ViewerCooling.pagesToCool(live, shown: shownPage?.id, driven: driven) {
      if let page = pages.first(where: { $0.id == id }) { cool(page) }
    }
  }

  /// Lets go of a live page and keeps its tab, with a last picture of a page the start page lists. A blank page's tab goes with it.
  private func cool(_ page: LivePage) {
    guard let place = pages.firstIndex(where: { $0 === page }) else { return }

    let isLast = pages.count { $0.itemId == page.itemId } == 1
    let takesPicture = !page.isBlank && !page.showsFailure && kept.contains { $0.id == page.itemId } && isLast

    pages.remove(at: place)
    driven.remove(page.id)

    if page.isBlank, isLast { tabs.discard(page.itemId) }

    Task {
      if takesPicture, let image = await page.snapshot() { thumbnails.setSnapshot(image, for: page.itemId) }

      viewController.remove(page)
      refresh()
    }
  }

  /// Closes a live page's tab, as a tool or the page itself asks.
  func close(_ page: LivePage) { closeTab(page.itemId) }

  /// The conversation is closing. A blank conversation that is discarded takes what was opened with it.
  func close(discarding: Bool) {
    isClosed = true
    for page in pages { viewController.remove(page) }

    pages = []
    viewController.stop()

    if discarding, let sessionId { store[sessionId] = nil }

    shelf?.close()
  }
}
