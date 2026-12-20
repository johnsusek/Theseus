import AppKit
import ClaudeEngine
import ClaudeWorkspace
import FolderKit
import TabKit
import TheseusCore
import TheseusUI
import WebKit

/// A conversation's Viewer: its tabs, what the conversation keeps for the start page, and the few pages that are loaded. A tab whose
/// page has gone cold keeps its place and loads again when it is selected.
@MainActor
final class Viewer: NSObject {
  @MainActor private final class HomeObservation {}

  var tabs = ViewerTabs()
  private var homeObservation: HomeObservation?
  private var itemHistory = ViewerItemHistory()
  private(set) lazy var livePages = ViewerLivePages(viewer: self)
  private(set) lazy var extensionPages = ViewerExtensionPages(viewer: self)
  private(set) lazy var modPages = ViewerModPages(viewer: self)
  let thumbnails = ViewerThumbnails()
  /// The file browser's commands, for the file showing.
  let fileActions = FileActions()
  let viewController = ViewerViewController()
  /// The off-screen window that holds the view while the conversation's window does not.
  var shelf: NSWindow?
  unowned let conversation: ConversationController
  private let store: ViewerStore
  private var sessionId: String?
  /// Claude showed something while the conversation was off screen, so the window's Viewer opens when it comes on screen.
  var opensWhenShown = false
  private var followedRevision: Int?
  /// The transcript changed during a turn and the start page has not listed it yet.
  private var homeIsStale = false
  /// Lets go of the pages of a conversation that has been off screen for a while.
  private var cooling: Task<Void, Never>?
  /// The SendUserFile calls already seen, so only one that finishes later opens its files; nil until the conversation first loads.
  private var sentCalls: Set<String>?
  /// The view has a window: the conversation's, or the off-screen one.
  var isPlaced = false
  private(set) var isClosed = false

  /// Whether the window shows its Viewer, for every conversation in it.
  var wantsShown: Bool { conversation.host.showsViewer }

  /// The place a file link asked for, scrolled to once its file shows.
  var revealing: (id: String, place: FilePlace)?
  /// The selected tab's id, nil while the start page is selected.
  var selectedId: String? { tabs.isHomeSelected ? nil : tabs.selection }
  var selected: ViewerItem? { selectedId.flatMap(item) }
  /// The selected tab's live page, which the tools call the tab in front.
  var shownPage: LivePage? { selectedId.flatMap(livePages.mostRecent(for:)) }
  /// The selected tab's extension page, while it is loaded.
  var shownExtension: ExtensionPage? { selectedId.flatMap(extensionPages.page(for:)) }
  /// The selected tab's mod pane.
  var shownMod: ModPanePage? { selectedId.flatMap(modPages.page(for:)) }
  /// The open tabs of mod panes, with their addresses.
  var modTabs: [(id: String, address: ModAddress)] { tabs.group.items.compactMap { tab in item(tab.id).flatMap { ModAddress($0.address) }.map { (tab.id, $0) } } }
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
    conversation.connectSidebar(to: fileActions)
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: ViewerStore.pinsChanged, object: store)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshHome), name: ViewerStore.tabsChanged, object: store)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshHome), name: LinkStore.pinsChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(filesRemoved(_:)), name: FileOperations.itemsRemoved, object: nil)
    syncPins()
    openOnPinned()
  }

  /// What the start page lists. A pinned server lists only among the pins.
  var home: ViewerHomeContent {
    let servers = servers
    let tasks = Set(conversation.host.servers.entries.filter(\.id.isTask).map(\.name))
    let pinned = conversation.app.linkStore.pins(in: conversation.project).compactMap { link -> ViewerPin? in
      switch link.kind {
      case .server: servers.first { $0.name == link.key }.map { ViewerPin(link: link, server: $0) }
      case .task: tasks.contains(link.key) ? ViewerPin(link: link) : nil
      case .file, .artifact, .trigger: ViewerPin(link: link)
      case .conversation, .page: nil
      }
    }
    let pinnedServers = Set(pinned.compactMap(\.server?.name))

    return ViewerHomeContent(mods: modTabs.compactMap { item($0.id) }, pinned: pinned,servers: servers.filter { !pinnedServers.contains($0.name) }, elsewhere: elsewhere)
  }

  /// What the transcript showed and what the user opened, resolved when the start page or an item needs it.
  private var kept: [ViewerItem] { itemHistory.kept(in: currentTranscript, folder: folder) }

  private var currentTranscript: Transcript? {
    guard let session = conversation.session, session.id == sessionId else { return nil }

    return session.transcript
  }

  var servers: [ViewerServer] {
    conversation.host.servers.entries.compactMap { entry in
      guard let address = entry.address else { return nil }

      return ViewerServer(name: entry.name, address: address, isRunning: entry.isRunning)
    }
  }

  /// The tabs open in the other conversations the window's sidebar shows rows for that are not open here, the most recently active conversation's first.
  var elsewhere: [ViewerItem] {
    let others = (conversation.host.sidebar?.shownSessions ?? []).filter { $0.id != sessionId }.sorted { $0.lastActive > $1.lastActive }
    let entries: [ViewerEntry] = others.flatMap { store[$0.id]?.tabs ?? [] }
    var seen = Set(tabs.group.items.map(\.id))

    return entries.compactMap { entry -> ViewerItem? in
      guard entry.id != ViewerTabs.homeId, !entry.address.isEmpty, seen.insert(entry.id).inserted else { return nil }

      return ViewerItem(id: entry.id, kind: ViewerItems.kind(of: entry.id), origin: .elsewhere, address: entry.address, title: entry.title)
    }
  }

  /// Shows what the start page lists now, while it is selected.
  @objc func refreshHome() {
    if isOnScreen, tabs.isHomeSelected { viewController.refreshHome() }
  }

  /// Closes the tabs of files moved to the Trash, and of files inside a trashed folder, unless they hold unsaved edits.
  @objc private func filesRemoved(_ notification: Notification) {
    guard let removed = notification.object as? [URL] else { return }

    let paths = removed.map(\.standardizedFileURL.path)
    let gone = tabs.group.items.map(\.id).filter { id in
      guard let item = item(id), item.kind == .file, viewController.fileView.dirtyDraftURL(at: URL(filePath: item.address)) == nil else { return false }

      return paths.contains { item.address == $0 || item.address.hasPrefix($0 + "/") }
    }

    for id in gone { closeTab(id) }
  }

  @objc private func pinsChanged() {
    guard tabs.group.items.filter(\.isPinned).map(\.id) != availablePins.map(\.id) else { return }

    syncPins()
    update()
  }

  /// A mod pin appears only in conversations whose mod roster contains the pane.
  private var availablePins: [ViewerEntry] {
    store.pinned(in: conversation.project).filter { entry in
      guard let address = ModAddress(entry.address) else { return true }

      return modPages.contains(address)
    }
  }

  func syncModTabs() {
    for (id, address) in modTabs where !modPages.contains(address) {
      tabs.discard(id)
      releaseTabContents(id, closingPane: false)
    }

    syncPins()
    update()
  }

  /// Opens the project's available pins at the front in their order. Pins already open keep their local addresses.
  private func syncPins() {
    let pinned = availablePins
    let ids = pinned.map(\.id)

    for tab in tabs.group.items where tab.isPinned && !ids.contains(tab.id) {
      if viewController.fileView.dirtyDraftURL(at: item(tab.id)?.fileURL) != nil {
        tabs.group.setPinned(false, for: tab.id)
      } else {
        tabs.discard(tab.id)
        releaseTabContents(tab.id, closingPane: false)
      }
    }

    for (index, entry) in pinned.enumerated() {
      if !tabs.contains(entry.id) {
        if itemHistory.place(for: entry.id) == nil { itemHistory.setPlace(entry) }

        tabs.group.open(tabItem(entry.id, pinned: true), selecting: false)
      }

      tabs.group.setPinned(true, for: entry.id)
      tabs.group.move(entry.id, to: index)
    }
  }

  /// Brings the tabs' titles, the saved state and the view in line.
  func refresh() {
    for tab in tabs.group.items where tab.id != ViewerTabs.homeId { updateTab(tab) }

    // Artifact, mount and mod addresses are internal, so their tabs offer no address field.
    let scheme = selectedId.flatMap(item).flatMap { URLComponents(string: $0.address)?.scheme } ?? ""
    viewController.strip.editsSelectedTab = ![LocalArtifact.scheme, MountAddress.scheme, ModAddress.scheme].contains(scheme)

    updateFileDraftIndicators()
    save()
    viewController.refresh()

    if !isOnScreen || !tabs.isHomeSelected {
      homeObservation = nil
    } else if homeObservation == nil {
      let observation = HomeObservation()
      homeObservation = observation
      keepCurrent(observation) { [weak self] _ in self?.refreshHome() }
    }
  }

  func refreshPageMetadata(for id: String) {
    if let tab = tabs.group.items.first(where: { $0.id == id }), updateTab(tab) {
      viewController.strip.group = tabs.group
    }

    save()
    refreshHome()
  }

  @discardableResult
  private func updateTab(_ tab: TabItem) -> Bool {
    guard let item = item(tab.id) else { return false }

    let title = title(of: item)
    let titleChanged = tab.title != title
    let toolTipChanged = tab.toolTip != item.address
    let fieldChanged = tab.fieldText != item.address

    if titleChanged { tabs.group.setTitle(title, for: tab.id) }

    if toolTipChanged { tabs.group.setToolTip(item.address, for: tab.id) }

    if fieldChanged { tabs.group.setFieldText(item.address, for: tab.id) }

    return titleChanged || toolTipChanged || fieldChanged
  }

  /// A tab's or the start page's item: one the conversation keeps, where its tab last was, or that place alone.
  func item(_ id: String) -> ViewerItem? {
    itemHistory.item(id, in: currentTranscript, folder: folder) ?? elsewhere.first { $0.id == id }
  }

  private func title(of item: ViewerItem) -> String { item.label.isEmpty ? String(localized: .viewerUntitled) : item.label }

  private func tabItem(_ id: String, pinned: Bool = false) -> TabItem {
    guard let item = item(id) else { return TabItem(id: id, title: String(localized: .viewerUntitled), icon: .symbol("globe"), isPinned: pinned) }

    let buttons = supportsReload(item) ? [TabButton(id: "reload", symbol: "arrow.clockwise", label: String(localized: .viewerTabReload))] : []
    let isPluggedIn = MountAddress(item.address) != nil || ModAddress(item.address) != nil
    let icon: TabItem.Icon = item.kind == .file ? .image(NSWorkspace.shared.icon(forFile: item.address)) : .symbol(isPluggedIn ? "puzzlepiece.extension" : "globe")

    return TabItem(id: id, title: title(of: item), icon: icon, toolTip: item.address, fieldText: item.address, buttons: buttons, isPinned: pinned)
  }

  // MARK: Session

  /// Takes the conversation's state whenever it changes. A turn's end frees the pages its tools used.
  func follow(_ session: Session, isBusy: Bool) {
    let changedSession = session.id != sessionId
    let needsUpdate = changedSession || session.transcriptRevision != followedRevision

    if needsUpdate {
      followedRevision = session.transcriptRevision
      itemHistory.invalidateTranscript()
    }

    if changedSession {
      adopt(session.id)
      modPages.observe(session)
    }

    if !isBusy { finishDriving() }

    if homeIsStale, !isBusy, !needsUpdate {
      homeIsStale = false
      return refreshHome()
    }

    guard needsUpdate else { return }

    if changedSession || tabs.group.items.contains(where: { $0.id != ViewerTabs.homeId && itemHistory.place(for: $0.id) == nil }) { update() }

    let sends = session.transcript.toolCalls.filter { $0.name == ViewerItems.sendFileToolName && $0.status == .completed }
    let fresh = sentCalls.map { seen in sends.filter { !seen.contains($0.id) } } ?? []
    sentCalls = Set(sends.map(\.id))

    for call in fresh {
      for file in SentFileShowing.files(of: call, in: folder) {
        if case .viewer(let target) = file.showing { show(target) }
      }
    }

    // Listing the start page rescans the whole transcript, so a turn that streams many messages lists it once, when it ends.
    homeIsStale = isBusy && !changedSession
    if !homeIsStale { refreshHome() }
  }

  /// Each live page holds a web process, so five minutes off screen cools every page and extension tab no running turn drives.
  func suspend() {
    followedRevision = nil
    cooling?.cancel()
    cooling = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(300))
      } catch {
        return
      }

      self?.livePages.coolSpares(all: true)
      self?.extensionPages.coolSpares(all: true)
    }
  }

  /// Loads the tab in front again when suspending cooled it.
  func resume() {
    cooling?.cancel()
    cooling = nil

    if let selected, selected.kind == .page, shownPage == nil, shownExtension == nil, shownMod == nil { present(selected.id) }
  }

  /// Brings back the session's saved tabs. What was opened before the session had an id, or under a session that started over, comes
  /// along.
  private func adopt(_ id: String) {
    let state = store[id]

    if let sessionId { store[sessionId] = nil }

    sessionId = id
    itemHistory.restoreOpened(state?.opened ?? [])
    sentCalls = nil

    if let state, !state.tabs.isEmpty || state.places != nil || state.selection != nil, [[], [ViewerTabs.homeId]].contains(tabs.group.items.filter({ !$0.isPinned }).map(\.id)) {
      var group = TabGroup()

      for entry in state.tabs + (state.places ?? []) where entry.id != ViewerTabs.homeId { itemHistory.setPlace(entry) }

      livePages.restoreTabs(state.tabs.map(\.id))

      for entry in state.tabs {
        let item = entry.id == ViewerTabs.homeId ? ViewerTabs.homeItem : tabItem(entry.id)

        group.open(item, selecting: false)
      }

      tabs.group = group
      syncPins()

      if let selection = state.selection { tabs.group.select(selection) }

      if tabs.group.items.isEmpty { tabs.openHome() }
    }

    // Every conversation saves the start page it opened with, which would come back beside the pins.
    openOnPinned()
    save()
  }

  /// A project with pinned tabs opens on the first of them instead of a start page that is the only other tab.
  private func openOnPinned() {
    guard tabs.group.items.filter({ !$0.isPinned }).map(\.id) == [ViewerTabs.homeId], let first = availablePins.first else { return }

    tabs.group.close(ViewerTabs.homeId)
    tabs.group.select(first.id)
  }

  /// Saves the conversation's tabs and any local addresses for the project's pins.
  private func save() {
    guard let sessionId else { return }

    let pins = store.pinned(in: conversation.project)
    let entries = tabs.group.items.compactMap { tab -> ViewerEntry? in
      if tab.id == ViewerTabs.homeId { return ViewerEntry(id: tab.id, address: "") }

      guard !pins.contains(where: { $0.id == tab.id }), let entry = item(tab.id)?.entry, !entry.address.isEmpty else { return nil }

      return entry
    }
    let places = pins.compactMap { pin -> ViewerEntry? in
      guard let place = itemHistory.place(for: pin.id), !place.address.isEmpty, place != pin else { return nil }

      return place
    }

    store[sessionId] = ViewerState(opened: itemHistory.opened, tabs: entries, places: places.isEmpty ? nil : places, selection: tabs.selection)
  }

  func isPinned(_ id: String) -> Bool { store.pinned(in: conversation.project).contains { $0.id == id } }

  /// A Viewer on screen loads the cold page it has selected, such as the one a relaunch brings back.
  func update() {
    guard !isClosed else { return }

    if isOnScreen, let selected, selected.kind == .page, shownPage == nil, shownExtension == nil, shownMod == nil { return present(selected.id) }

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

    if item.kind == .file {
      var isFolder = false

      do {
        isFolder = try URL(filePath: item.address).resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
      } catch CocoaError.fileReadNoSuchFile {
      } catch {
        log.error("Could not read \(item.address, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      // Revealed rather than opened, because opening a package such as an app launches it.
      if isFolder {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: item.address)])
        return
      }
    }

    // Files and tabs from other conversations keep their place when they open here.
    if item.kind == .file || item.origin == .elsewhere { itemHistory.setPlace(item.entry) }

    if tabs.contains(id) { tabs.group.select(id) } else { tabs.open(tabItem(id)) }

    if item.kind == .page {
      if let address = MountAddress(item.address) {
        extensionPages.activate(item, address: address)
      } else if let address = ModAddress(item.address) {
        modPages.activate(item, address: address)
      } else if URL(string: item.address)?.scheme != MountAddress.scheme {
        livePages.activate(item)
      }
    }

    let file = item.kind == .file ? URL(filePath: item.address) : URL(string: item.address).flatMap { $0.isFileURL ? $0 : nil }

    if let file, conversation.isShown { conversation.host.files?.reveal(file) }

    livePages.coolSpares()
    extensionPages.coolSpares()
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

    if case .button(let id, "reload") = action, isVisible { return reload(id) }

    // Closing the start page as the last tab would only open it again, so it closes the Viewer.
    if case .close(ViewerTabs.homeId) = action, tabs.group.items.map(\.id) == [ViewerTabs.homeId] { return hide() }

    let project = conversation.project

    switch action {
    case .togglePin(let id):
      if isPinned(id) {
        tabs.group.setPinned(false, for: id)
        tabs.group.move(id, to: availablePins.count - 1)
        store.unpin(id, in: project)
        update()
      } else if let entry = item(id)?.entry {
        store.pin(entry, in: project)
      }
    case .move(let id, let destination):
      if isPinned(id) {
        let all = store.pinned(in: project).filter { $0.id != id }
        let visible = availablePins.filter { $0.id != id }
        let index = min(max(0, destination), visible.count)
        let anchor = index < visible.count ? visible[index].id : visible.last?.id
        let storedIndex = anchor.flatMap { anchor in all.firstIndex { $0.id == anchor } } ?? 0

        store.movePin(id, to: storedIndex + (index == visible.count && anchor != nil ? 1 : 0), in: project)
      } else {
        let index = max(availablePins.count, destination)
        change { $0.apply(.move(id, to: index)) }
      }
    case .close(let id):
      change(unpinning: id) { $0.apply(action) }
    default:
      change { $0.apply(action) }
    }
  }

  /// Changes the tabs, first asking about unsaved files in the tabs the change closes. When it asks, it returns the task that resolves
  /// to whether the change went ahead.
  @discardableResult
  func change(unpinning pin: String? = nil, _ mutate: @escaping (inout ViewerTabs) -> Void) -> Task<Bool, Never>? {
    var next = tabs
    mutate(&next)
    let removing = tabs.group.items.map(\.id).filter { !next.contains($0) }
    let drafts = viewController.fileView.dirtyDraftURLs(at: removing.lazy.compactMap { self.item($0)?.fileURL })
    guard !drafts.isEmpty else {
      applyTabs(next, unpinning: pin)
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

      applyTabs(updated, unpinning: pin)
      return true
    }
  }

  private func applyTabs(_ next: ViewerTabs, unpinning pin: String?) {
    let removed = tabs.group.items.map(\.id).filter { !next.contains($0) }
    tabs = next

    for id in removed { releaseTabContents(id) }

    if let pin, removed.contains(pin) { store.unpin(pin, in: conversation.project) }

    update()
  }

  private func releaseTabContents(_ id: String, closingPane: Bool = true) {
    if let url = item(id)?.fileURL { viewController.fileView.closeDraft(at: url) }

    if closingPane, let address = item(id).flatMap({ ModAddress($0.address) }) { modPages.closePane(address) }

    livePages.close(for: id)
    extensionPages.close(for: id)
    modPages.close(for: id)
  }

  func supportsReload(_ item: ViewerItem) -> Bool {
    guard let address = MountAddress(item.address) else { return true }

    let loader = conversation.app.extensionLoader
    return loader.folder(for: address).map { loader.approval(of: $0) == .on } ?? false
  }

  /// Reloads the page, mod drawing or file, or recompiles the native artifact.
  func reload(_ id: String) {
    guard let item = item(id), supportsReload(item) else { return }

    if MountAddress(item.address) != nil {
      if extensionPages.page(for: id) == nil { present(id) }

      extensionPages.page(for: id)?.loaded.build.rebuild()
      return
    }

    if let page = modPages.page(for: id) { return page.render() }

    if let webView = livePages.mostRecent(for: id)?.webView {
      webView.reload()
      return
    }

    guard id == selectedId else { return }
    guard let url = item.fileURL else { return present(id) }
    guard let draft = viewController.fileView.dirtyDraftURL(at: url) else { return viewController.reloadFile() }
    guard let check = viewController.fileView.discardCheck(at: draft) else { return }

    Task { [weak self] in
      guard let self, await viewController.confirmReloadingFile(draft, in: conversation.window), !isClosed, id == selectedId else { return }
      guard viewController.fileView.canDiscard(check, at: draft) else { return }

      viewController.reloadFile(discardingDraft: true)
    }
  }

  /// Selects the next or previous tab, around the ends.
  func step(_ offset: Int) {
    tabs.group.cycle(offset)

    if let selection = tabs.selection { present(selection) }
  }

  func closeArtifact(_ artifact: String) {
    let tabIds = tabs.group.items.map(\.id).filter { id in
      item(id).flatMap { MountAddress($0.address) }?.artifact == artifact
    }
    let pageIds = extensionPages.loaded.filter { $0.loaded.id == artifact }.map(\.itemId)

    for id in Set(tabIds + pageIds) { closeTab(id) }
  }

  func closeTab(_ id: String) {
    guard tabs.contains(id) else {
      livePages.close(for: id)
      extensionPages.close(for: id)
      modPages.close(for: id)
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
    reveal()
    refresh()
    viewController.focusAddress()
  }

  // MARK: File drafts

  var hasUnsavedFileDrafts: Bool { viewController.fileView.hasDirtyDrafts }

  func confirmClosingFileDrafts(in window: NSWindow?) async -> Bool {
    await viewController.confirmClosingFileDrafts(in: window)
  }

  func updateFileDraftIndicators() {
    let file = viewController.fileView
    let hasDrafts = file.hasDirtyDrafts

    for tab in tabs.group.items {
      let edited = hasDrafts && file.dirtyDraftURL(at: item(tab.id)?.fileURL) != nil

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
    case .file(let url, let place):
      let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)
      revealing = place.map { (entry.id, $0) }

      if !tabs.contains(entry.id) { itemHistory.setPlace(entry) }

      itemHistory.keep(entry, in: currentTranscript, folder: folder)
      tabs.open(tabItem(entry.id))
      present(entry.id)
    }

    reveal()
  }

  /// Loads what was typed in the address field.
  func openTyped(_ text: String) {
    guard let url = BrowserAddress.url(from: text, in: folder) else { return NSSound.beep() }

    open(url, reloads: true)
  }

  /// Loads `url` for the user where its site already shows, in the blank page showing or in a new page, and selects it. The page it
  /// lands on is kept.
  private func open(_ url: URL, reloads: Bool) {
    if url.scheme == MountAddress.scheme {
      guard let address = MountAddress(url.absoluteString), let id = ViewerItems.pageId(url) else { return NSSound.beep() }

      let loader = conversation.app.extensionLoader
      let title = item(id)?.title ?? (address.mount.isEmpty ? loader.folder(for: address).map(loader.name(of:)) : nil) ?? address.mount

      itemHistory.keep(ViewerEntry(id: id, address: url.absoluteString, title: title), in: currentTranscript, folder: folder)
      return present(id)
    }

    if let address = ModAddress(url.absoluteString), let id = ViewerItems.pageId(url) {
      itemHistory.keep(ViewerEntry(id: id, address: url.absoluteString, title: item(id)?.title ?? address.pane), in: currentTranscript, folder: folder)
      return present(id)
    }

    let page = livePages.page(showing: url, isUsers: true)

    if reloads || page.url != url {
      page.opensForUser = true
      livePages.load(url, in: page)
    } else {
      keep(page)
    }

    bring(page)
  }

  @discardableResult
  func keep(_ page: LivePage) -> Bool {
    guard let url = page.url, let id = ViewerItems.pageId(url), id == page.itemId || isPinned(page.itemId) else { return false }

    return itemHistory.keep(ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title), in: currentTranscript, folder: folder)
  }

  /// Shows a file the start page renamed under its new name. What the user opened and the file's tab go there with it; what the
  /// transcript showed stays under the old path. A pinned file's pin follows it, in every Viewer of the project.
  private func showRenamed(_ url: URL, from source: URL) {
    let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)
    let pins = store.pinned(in: conversation.project)

    // A path under /private gets a different id once its file is gone, so the old item is found by the path it showed.
    let old = kept.first { $0.kind == .file && item($0.id)?.address == source.path }?.id ?? pins.first { $0.address == source.path }?.id

    if let old, viewController.fileView.dirtyDraftURL(at: source) == nil {
      viewController.fileView.closeDraft(at: source)
      itemHistory.rename(old, to: entry)

      if tabs.contains(old) { tabs.rename(old, to: tabItem(entry.id)) }

      // The tab already has the new id, so this Viewer has nothing to sync; the others swap the old pin's tab for the new one.
      if pins.contains(where: { $0.id == old }) { store.replacePin(old, with: entry, in: conversation.project) }
    }

    show(.file(url))
  }

  // MARK: Live pages

  /// A turn's end frees the pages and extension tabs its tools used.
  func finishDriving() {
    livePages.finishDriving()
    extensionPages.finishDriving()
  }

  /// Opens an extension's tab, titled with the tab's title, and brings the Viewer on screen.
  func show(_ address: MountAddress, title: String) {
    let url = address.url
    guard let id = ViewerItems.pageId(url) else { return }

    itemHistory.keep(ViewerEntry(id: id, address: url.absoluteString, title: title), in: currentTranscript, folder: folder)
    present(id)
    reveal()
  }

  /// Opens a mod pane's tab, titled with the pane's title. Selecting it brings the Viewer on screen.
  func show(_ pane: ModPane, selecting: Bool) {
    let url = ModAddress(plugin: pane.plugin, pane: pane.id).url
    guard let id = ViewerItems.pageId(url) else { return }

    itemHistory.keep(ViewerEntry(id: id, address: url.absoluteString, title: pane.title), in: currentTranscript, folder: folder)
    guard selecting else {
      if !tabs.contains(id) { tabs.open(tabItem(id), selecting: false) }

      return refresh()
    }

    present(id)
    reveal()
  }

  /// Opens an artifact's page, or a native artifact's first tab, titled with its manifest's name, and brings the Viewer on screen.
  func show(_ artifact: LocalArtifact) {
    guard let id = ViewerItems.pageId(artifact.url) else { return }

    itemHistory.keep(ViewerEntry(id: id, address: artifact.url.absoluteString, title: artifact.manifest.name), in: currentTranscript, folder: folder)
    present(id)
    show()
  }

  /// A page needs a window to have a size, also while nobody looks.
  func prepareToShowPage() {
    guard !isPlaced else { return }

    isPlaced = true
    place()
  }

  /// A new blank page in a selected tab. `configuration` comes from WebKit when a page opens a window.
  @discardableResult
  func openPage(isUsers: Bool, configuration: WKWebViewConfiguration? = nil) -> LivePage {
    let page = livePages.open(itemId: nil, isUsers: isUsers, configuration: configuration)

    bring(page)
    return page
  }

  /// Selects a live page's tab, opening one for it, and shows the page.
  func bring(_ page: LivePage) {
    livePages.use(page)

    if item(page.itemId) == nil { itemHistory.setPlace(ViewerEntry(id: page.itemId, address: page.isBlank ? "" : page.url?.absoluteString ?? "", title: page.title)) }

    present(page.itemId)
  }

  /// A tool is using the page, which keeps it live until the turn ends. A page in the background marks its tab.
  func drive(_ page: LivePage) {
    livePages.drive(page)
    markDriven(page.itemId, isShown: page === shownPage)
  }

  func drive(_ page: ExtensionPage) {
    extensionPages.drive(page)
    markDriven(page.itemId, isShown: page === shownExtension)
  }

  private func markDriven(_ itemId: String, isShown: Bool) {
    guard !isShown, tabs.group.items.contains(where: { $0.id == itemId && !$0.hasActivity }) else { return }

    tabs.group.setActivity(true, for: itemId)
    refresh()
  }

  /// The extension tab a tool names by its tab id, or the one in front when the tool names no tab.
  func extensionTab(_ id: String?) -> ExtensionPage? { id.map(extensionPages.page(withId:)) ?? shownExtension }

  /// Moves a page's tab after it navigates to another site's item.
  func pageMoved(_ page: LivePage, from old: String, address: String) {
    let id = page.itemId

    if item(id) == nil { itemHistory.setPlace(ViewerEntry(id: id, address: address, title: page.title)) }

    if tabs.contains(old) { tabs.rename(old, to: tabItem(id)) }
  }

  /// Keeps where a page is under its item, for when the page has gone cold, and with what the user opened.
  func remember(_ page: LivePage) -> Bool {
    guard !page.showsFailure, let url = page.url, let id = ViewerItems.pageId(url), id == page.itemId || isPinned(page.itemId) else { return false }

    return itemHistory.remember(ViewerEntry(id: page.itemId, address: url.absoluteString, title: page.title))
  }

  func keepsItem(_ id: String) -> Bool { kept.contains { $0.id == id } }

  func discardBlankTab(_ id: String) {
    if !isPinned(id) { tabs.discard(id) }
  }

  /// Closes a live page, as a tool or the page itself asks. Pages on one site share a tab, which closes only with the last of them.
  func close(_ page: LivePage) {
    guard livePages.loaded.contains(where: { $0 !== page && $0.itemId == page.itemId }) else { return closeTab(page.itemId) }

    let wasShown = page === shownPage
    livePages.close(page)

    if wasShown, let next = livePages.mostRecent(for: page.itemId) { bring(next) } else { refresh() }
  }

  /// The conversation is closing. A blank conversation that is discarded takes what was opened with it.
  func close(discarding: Bool) {
    isClosed = true
    homeObservation = nil
    cooling?.cancel()
    cooling = nil
    // Something can keep the Viewer alive past its unowned conversation, so a later sidebar or store post must not reach it.
    NotificationCenter.default.removeObserver(self)

    livePages.close()
    extensionPages.close()
    modPages.close()
    viewController.stop()

    if discarding {
      if let sessionId { store[sessionId] = nil }

      if let id = conversation.session?.id, id != sessionId { store[id] = nil }
    }

    shelf?.close()
  }
}
