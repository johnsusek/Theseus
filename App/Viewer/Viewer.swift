import AppKit
import ClaudeEngine
import ClaudeWorkspace
import MacTabs
import WebKit

/// What a conversation asks its Viewer to show.
enum ViewerTarget {
  /// A page, by an address or a file path.
  case page(String)
  case file(URL)
}

/// A conversation's Viewer: the pages and files the conversation showed, which one is selected, and the few pages that are loaded.
/// The items come from the transcript, so nothing closes them; a page only goes cold, and loads again when it is shown.
@MainActor
final class Viewer: NSObject {
  static let detachedKey = "ViewerDetached"
  /// Posted when the detached or thumbnails default changes, which every Viewer shares.
  static let settingsChanged = Notification.Name("ViewerSettingsChanged")

  private(set) var items: [ViewerItem] = []
  private(set) var selectedId: String?
  /// A kept item whose page the user just closed, which stays cold until it is picked again.
  private var closedId: String?
  /// The pages loaded now, which Claude's browser tools call tabs.
  private(set) var pages: [LivePage] = []
  let thumbnails = ViewerThumbnails()
  /// The file browser's commands, for the files the Viewer lists.
  let fileActions = FileActions()
  let viewController = ViewerViewController()
  lazy var windowController = ViewerWindowController(viewer: self)
  unowned let conversation: ConversationController
  private let store: ViewerStore<OpenedPage>
  private var sessionId: String?
  private var messageCount = -1
  /// The items the conversation keeps, as the transcript and the opened pages give them.
  private var kept: [ViewerItem] = []
  private var opened: [OpenedPage] = []
  private(set) var fileTabs = TabGroup()
  private var fileTabStore: ViewerStore<SavedViewerFileTab> { conversation.host.app.openedFileTabs }
  /// Where each page item's page last was, which a cold page loads again.
  private var remembered: [String: (address: String, title: String)] = [:]
  /// The live pages a tool used in the running turn.
  private var driven: Set<String> = []
  private var pageCount = 0
  private var uses = 0
  /// The view has a window: the conversation's, or the Viewer's own.
  var isPlaced = false
  private(set) var isClosed = false

  /// The prompt's Attachments popover, which lists the items the conversation showed.
  let attachments = ControlPopover()
  /// The Viewer's items changed, or what is selected, or their pictures.
  var onRefresh: () -> Void = {}

  var selected: ViewerItem? { items.first { $0.id == selectedId } }
  /// What the conversation showed, which the prompt's Attachments popover lists in place of the Viewer's grid.
  var attachedItems: [ViewerItem] { items.filter(\.isPinned) }
  var attachmentsController: ViewerAttachmentsController? { attachments.popover?.contentViewController as? ViewerAttachmentsController }
  /// The selected item's live page, which the tools call the tab in front.
  var shownPage: LivePage? { selectedId.flatMap(livePage) }
  var folder: URL { conversation.folder }

  init(conversation: ConversationController, store: ViewerStore<OpenedPage>) {
    self.conversation = conversation
    self.store = store
    super.init()
    viewController.viewer = self
    thumbnails.onChange = { [unowned self] in refresh() }
    fileActions.window = { [unowned self] in viewController.view.window }
    fileActions.selection = { [unowned self] in selected.flatMap { $0.kind == .file ? [URL(filePath: $0.address)] : nil } ?? [] }
    fileActions.quickLook = { [unowned self] url in viewController.quickLook(url) }
    fileActions.beginRename = { [unowned self] url in viewController.beginRename(url) }
    // A renamed file shows under its new name; a new folder has nothing to show.
    fileActions.onPlace = { [unowned self] url, isNew in if !isNew { show(.file(url)) } }
    NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: Self.settingsChanged, object: nil)
  }

  @objc private func settingsChanged() {
    place()
    refresh()
  }

  /// Brings everything that shows the items in line: the Viewer's view, the Attachments popover and the prompt's count.
  func refresh() {
    viewController.refresh()
    attachmentsController?.refresh()
    onRefresh()
  }

  func livePage(for id: String) -> LivePage? { pages.filter { $0.itemId == id }.max { $0.lastUsed < $1.lastUsed } }

  // MARK: Items

  /// Takes the conversation's state whenever it changes. A turn's end frees the pages its tools used.
  func follow(_ session: Session, isBusy: Bool) {
    if session.id != sessionId { adopt(session.id) }

    if !isBusy { finishDriving() }

    guard session.transcript.messages.count != messageCount else { return }

    messageCount = session.transcript.messages.count
    kept = ViewerItems.kept(in: session.transcript, opened: opened, folder: folder)
    list()
  }

  func finishDriving() {
    guard !driven.isEmpty else { return }

    driven = []
    coolSpares()
  }

  func suspend() { messageCount = -1 }

  /// Pages opened before the session had an id, or under a session that started over, come along.
  private func adopt(_ id: String) {
    if let sessionId {
      store[sessionId] = []
      fileTabStore[sessionId] = []
    }

    sessionId = id
    opened = store[id] + opened.filter { !store[id].contains($0) }
    store[id] = opened

    let savedTabs = fileTabStore[id]

    for tab in savedTabs {
      openFile(URL(filePath: tab.path), kind: tab.isPinned ? .pinned : .regular, selecting: false)
    }

    if selectedId == nil, let saved = savedTabs.first(where: \.isSelected) {
      selectedId = ViewerItems.fileId(URL(filePath: saved.path))
    }

    saveFileTabs()
    messageCount = -1
  }

  /// Rebuilds the list from the kept items, the live pages and the open file tabs. A selection that left the list moves to its neighbor,
  /// and a Viewer that is shown always has one.
  func list() {
    guard !isClosed else { return }

    var kept = kept

    for index in kept.indices {
      guard let seen = remembered[kept[index].id] else { continue }

      kept[index].address = seen.address
      kept[index].title = seen.title
    }

    let keptIds = Set(kept.map(\.id))
    var passing = pages.filter { !keptIds.contains($0.itemId) }.map { ViewerItem(id: $0.itemId, kind: .page, origin: $0.isUsers ? .opened : .browser, address: $0.isBlank ? "" : $0.url?.absoluteString ?? "", title: $0.title) }

    for tab in fileTabs.items {
      let id = ViewerItems.fileId(URL(filePath: tab.id))

      if !keptIds.contains(id) { passing.append(ViewerItem(id: id, kind: .file, origin: .browsed, address: tab.id)) }
    }

    let old = items
    items = ViewerItems.listed(old, kept: kept, passing: passing)

    if let selectedId, !items.contains(where: { $0.id == selectedId }) { self.selectedId = ViewerItems.neighbor(of: selectedId, in: old, now: items) }

    if selectedId == nil, wantsShown { selectedId = items.last?.id }

    // A Viewer on screen loads the cold page it has selected, such as the one a relaunch brings back.
    if isOnScreen, let selectedId, selectedId != closedId, selected?.kind == .page, shownPage == nil { return present(selectedId) }

    refresh()
  }

  /// Shows an item: selects it, loads its page when that has gone cold, and selects its file in the files sidebar of a conversation
  /// on screen.
  func present(_ id: String) {
    guard let item = items.first(where: { $0.id == id }) else { return }

    selectedId = id
    saveFileTabs()
    closedId = nil

    if item.kind == .page { use(livePage(for: id) ?? revive(item)) }

    let file = item.kind == .file ? URL(filePath: item.address) : URL(string: item.address).flatMap { $0.isFileURL ? $0 : nil }

    if let file, conversation.host.current === conversation { conversation.host.files.reveal(file) }

    coolSpares()
    refresh()
  }

  /// Takes an item the conversation did not show out of the list: closes its pages, and forgets a page the user opened or the file
  /// they browsed.
  func remove(_ id: String) {
    guard let item = items.first(where: { $0.id == id }), !item.isPinned else { return }

    if item.kind == .file {
      return handleFileTab(.close(item.address))
    }

    opened.removeAll { URL(string: $0.address).flatMap(ViewerItems.pageId) == id }
    remembered[id] = nil

    for page in pages where page.itemId == id {
      viewController.remove(page)
      driven.remove(page.id)
    }

    pages.removeAll { $0.itemId == id }
    kept.removeAll { $0.id == id }
    save()
    list()
  }

  private func save() {
    if let sessionId { store[sessionId] = opened }
  }

  // MARK: Showing

  /// Shows a page or a file and brings the Viewer on screen, without taking the keyboard. A file the conversation has not shown is
  /// opened in a preview tab. A new page is kept as one the user opened.
  func show(_ target: ViewerTarget) {
    switch target {
    case .page(let address):
      guard let url = BrowserAddress.url(from: address, in: folder) else { return NSSound.beep() }

      open(url, reloads: false)
    case .file(let url):
      let id = ViewerItems.fileId(url)

      if !kept.contains(where: { $0.id == id }) { return openFileTab(url, preview: true) }

      present(id)
    }

    show()
  }

  func openFileTab(_ url: URL, preview: Bool) {
    let id = ViewerItems.fileId(url)
    let before = fileTabs
    openFile(url, kind: preview ? .preview : .regular)
    guard before != fileTabs || selectedId != id || !wantsShown else { return }

    list()
    present(id)
    show()
  }

  private func openFile(_ url: URL, kind: TabItem.Kind, selecting: Bool = true) {
    let file = url.standardizedFileURL
    fileTabs.open(.init(id: file.path, title: file.lastPathComponent, symbol: "doc", kind: kind), selecting: selecting)
  }

  func handleFileTab(_ action: TabAction) {
    let previous = fileTabs.items.first { ViewerItems.fileId(URL(filePath: $0.id)) == selectedId }?.id

    if let previous { fileTabs.select(previous) }

    switch action {
    case .newTab: return
    case .select(let path):
      present(ViewerItems.fileId(URL(filePath: path)))
      return
    case .close(let path): fileTabs.close(path)
    case .closeOthers(let path): fileTabs.closeOthers(keeping: path)
    case .promote(let path): fileTabs.promote(path)
    case .togglePin(let path): fileTabs.setPinned(fileTabs.items.first { $0.id == path }?.kind != .pinned, for: path)
    case .move(let path, let before): fileTabs.move(path, before: before)
    }

    list()

    if let previous, !fileTabs.items.contains(where: { $0.id == previous }), let next = fileTabs.selection {
      present(ViewerItems.fileId(URL(filePath: next)))
    }

    saveFileTabs()
  }

  private func saveFileTabs() {
    guard let sessionId else { return }

    fileTabStore[sessionId] = fileTabs.items.compactMap { tab in
      guard tab.kind != .preview else { return nil }

      let id = ViewerItems.fileId(URL(filePath: tab.id))
      return SavedViewerFileTab(path: tab.id, isPinned: tab.kind == .pinned, isSelected: selectedId == id)
    }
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

  /// Loads a cold item's page again where it last was.
  private func revive(_ item: ViewerItem) -> LivePage {
    let page = makePage(itemId: item.id, isUsers: item.origin == .opened)

    if let url = URL(string: item.address) { page.load(url, readAccess: folder) }

    return page
  }

  /// A new blank page, selected, listed with the user's items when `isUsers` and with Claude's otherwise. `configuration` comes from
  /// WebKit when a page opens a window.
  @discardableResult
  func openPage(isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    let page = makePage(itemId: nil, isUsers: isUsers, configuration: configuration)

    bring(page)
    return page
  }

  /// Selects a live page's item and shows the page.
  func bring(_ page: LivePage) {
    use(page)
    list()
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

      if items.contains(where: { $0.id == id }) { return makePage(itemId: id, isUsers: isUsers) }
    }

    return shownPage.flatMap { $0.isBlank ? $0 : nil } ?? makePage(itemId: nil, isUsers: isUsers)
  }

  /// A tool is using the page, which keeps it live until the turn ends.
  func drive(_ page: LivePage) {
    driven.insert(page.id)
    use(page)
  }

  /// Loads an address or a file path in a page.
  func load(_ address: String, in page: LivePage) throws {
    guard let url = BrowserAddress.url(from: address, in: folder) else { throw ToolFailure("\(address) is not an address.") }

    load(url, in: page)
  }

  private func load(_ url: URL, in page: LivePage) {
    // A blank page takes its place under the site it is loading at once.
    if page.isBlank, let id = ViewerItems.pageId(url) { move(page, to: id) }

    page.load(url, readAccess: folder)
    list()
  }

  /// Moves a page to another item, and the selection with it when the page was the one showing.
  private func move(_ page: LivePage, to id: String) {
    guard id != page.itemId else { return }

    let wasShown = shownPage === page

    page.itemId = id

    if wasShown { selectedId = id }
  }

  /// A live page's title, address or loading changed.
  func pageChanged(_ page: LivePage) {
    guard pages.contains(where: { $0 === page }) else { return }

    remember(page)
    list()
  }

  /// A live page finished a load, which says which site it is on from here. A page the user asked for is kept, and the item gets a
  /// new picture once the page has drawn.
  func pageLoaded(_ page: LivePage, isFailure: Bool) {
    guard pages.contains(where: { $0 === page }) else { return }

    move(page, to: page.url.flatMap(ViewerItems.pageId) ?? page.blankItemId)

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
    list()
  }

  /// Keeps where a page is under its item, for when the page has gone cold, and in the store when the user opened it.
  private func remember(_ page: LivePage) {
    guard !page.showsFailure, let url = page.url, ViewerItems.pageId(url) == page.itemId else { return }

    remembered[page.itemId] = (url.absoluteString, page.title)

    guard let place = opened.firstIndex(where: { URL(string: $0.address).flatMap(ViewerItems.pageId) == page.itemId }) else { return }

    opened[place].address = url.absoluteString
    opened[place].title = page.title
    save()
  }

  /// Makes a page's site one of the conversation's items, as a page the user opened.
  private func keep(_ page: LivePage) {
    guard let url = page.url, ViewerItems.pageId(url) == page.itemId, !kept.contains(where: { $0.id == page.itemId }) else { return }

    opened.append(OpenedPage(address: url.absoluteString, title: page.title))
    save()
    kept.append(ViewerItem(id: page.itemId, kind: .page, origin: .opened, address: url.absoluteString, title: page.title))
  }

  /// Lets go of the least recently used pages beyond the few that stay live.
  private func coolSpares() {
    let live = pages.map { ViewerCooling.Page(id: $0.id, lastUsed: $0.lastUsed) }

    for id in ViewerCooling.pagesToCool(live, shown: shownPage?.id, driven: driven) {
      if let page = pages.first(where: { $0.id == id }) { close(page) }
    }
  }

  /// Lets go of a live page. An item the conversation keeps stays, with a last picture of the page and its address, and loads again
  /// when it is shown; a passing page leaves the list.
  func close(_ page: LivePage) {
    guard let place = pages.firstIndex(where: { $0 === page }) else { return }

    let takesPicture = !page.isBlank && !page.showsFailure && kept.contains { $0.id == page.itemId } && pages.count { $0.itemId == page.itemId } == 1

    pages.remove(at: place)
    driven.remove(page.id)

    if page.itemId == selectedId { closedId = page.itemId }

    Task {
      if takesPicture, let image = await page.snapshot() { thumbnails.setSnapshot(image, for: page.itemId) }

      viewController.remove(page)
      list()
    }
  }

  /// The conversation is closing. A blank conversation that is discarded takes its opened pages with it.
  func close(discarding: Bool) {
    isClosed = true
    for page in pages { viewController.remove(page) }

    pages = []
    viewController.stop()

    if discarding {
      opened = []
      fileTabs = TabGroup()
      save()
      saveFileTabs()
    }

    if isPlaced { windowController.close() }
  }
}
