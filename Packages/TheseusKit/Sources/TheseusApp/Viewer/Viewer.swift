import AppKit
import ClaudeWorkspace
import ConversationKit
import FolderKit
import TabKit
import TheseusCore
import TheseusUI
import WebKit

/// A project window's Viewer, which every conversation in the window shares: its tabs, what the conversations showed, and the few pages
/// that are loaded. A tab whose page has gone cold keeps its place and loads again when it is selected.
@MainActor
final class Viewer: NSObject {
  @MainActor private final class HomeObservation {}

  var tabs = ViewerTabs()
  /// The pins the strip showed when they last changed, only to tell which ones left.
  private var shownPins: [ViewerEntry] = []
  /// The icons of the open and pinned file and applet tabs by tab id, since a file's icon is a new image each time it is read and an
  /// applet's needs its manifest read. An applet's is read again when the runtime's revision changes.
  private var tabIcons: [String: NSImage] = [:]
  /// Whether each open or pinned tab offers a reload button, as of the applet runtime's `reloadRevision`, since telling it for a
  /// applet reads its manifest.
  private var reloadable: [String: Bool] = [:]
  private var reloadRevision = -1
  private var homeObservation: HomeObservation?
  /// The saved tabs, what the conversations showed and the user opened, and the project's pins.
  let record: ViewerRecord
  /// The sessions whose transcripts changed since the kept items last took them in.
  private var staleTranscripts: Set<String> = []
  private(set) lazy var pages = ViewerPageCache(viewer: self)
  private(set) lazy var livePages = ViewerLivePages(viewer: self, services: services)
  private(set) lazy var appletPages = ViewerAppletPages(viewer: self, runtime: services.applets)
  private(set) lazy var modPages = ViewerModPages(viewer: self)
  let thumbnails = ViewerThumbnails()
  /// The file browser's commands, for the file showing.
  let fileActions = FileActions()
  let viewController: ViewerViewController
  /// The unsaved edits of the files in the tabs, and the alerts that ask about them.
  private(set) lazy var drafts = ViewerDrafts(files: viewController.fileView, viewer: self)
  /// The commands for the applet a tab or the sidebar shows.
  private(set) lazy var libraryCommands = LibraryCommands(viewer: self, services: services)
  /// The off-screen window that holds the view while its window does not.
  var shelf: NSWindow?
  unowned let projectWindow: ProjectWindowController
  let services: AppServices
  /// The view has a window: the project window, the Viewer window, or the off-screen one.
  var isPlaced = false
  private(set) var isClosed = false

  /// The place a file link asked for, scrolled to once its file shows.
  var revealing: (id: String, place: FilePlace)?
  /// The selected tab's id, nil while the start page is selected.
  var selectedId: String? { tabs.isHomeSelected ? nil : tabs.selection }
  var selected: ViewerItem? { selectedId.flatMap(item) }
  /// The selected tab's page, while it is loaded.
  var shown: (any ViewerTabPage)? { selectedId.flatMap(pages.mostRecent(for:)) }
  /// The selected tab's live page, which the tools call the tab in front.
  var shownPage: LivePage? { shown as? LivePage }
  var shownAppletPage: AppletPage? { shown as? AppletPage }
  var shownMod: ModPanePage? { shown as? ModPanePage }
  /// The open tabs of mod panes, with their addresses.
  var modTabs: [(id: String, address: ModAddress)] { tabIds.compactMap { id in item(id).flatMap { ModAddress($0.address) }.map { (id, $0) } } }
  var folder: URL { projectWindow.project }
  /// The conversation on screen in the window.
  var conversation: ConversationController? { projectWindow.current }

  init(projectWindow: ProjectWindowController, services: AppServices) {
    self.projectWindow = projectWindow
    self.services = services
    viewController = ViewerViewController(services: services)
    let project = projectWindow.project
    // The quick conversation's window is a second window of its project.
    let key = (projectWindow.isProject ? "" : "quick:") + project.standardizedFileURL.path
    record = ViewerRecord(store: services.viewers, key: key, project: services.projectStates.state(of: project))
    super.init()
    viewController.viewer = self
    thumbnails.onChange = { [unowned self] in viewController.refreshHomeThumbnails() }
    fileActions.window = { [unowned self] in viewController.view.window }
    fileActions.selection = { [unowned self] in selected.flatMap { $0.kind == .file ? [URL(filePath: $0.address)] : nil } ?? [] }
    fileActions.quickLook = { [unowned self] urls in urls.first.map(viewController.quickLook) }
    fileActions.beginRename = { [unowned self] url in viewController.beginRename(url) }
    // A new folder has nothing to show.
    fileActions.onPlace = { [unowned self] url, source in if let source { showRenamed(url, from: source) } }
    projectWindow.connectSidebar(to: fileActions)
    NotificationCenter.default.addObserver(self, selector: #selector(filesRemoved(_:)), name: FileOperations.itemsRemoved, object: nil)
    pinsChanged()
    restore()
    // Takes in the project's pinned tabs as they change. A closed Viewer reads nothing, which ends the observation.
    keepCurrent(self) { viewer in
      guard !viewer.isClosed, viewer.shownPins != viewer.availablePins else { return }

      viewer.pinsChanged()
      viewer.update()
    }
  }

  /// What the start page lists. A bookmarked server lists only among the bookmarks.
  var home: ViewerHomeContent {
    let servers = servers
    let tasks = Set(projectWindow.servers.entries.filter(\.id.isTask).map(\.name))
    let bookmarked = services.bookmarkStore.bookmarks(in: folder).compactMap { link -> ViewerBookmark? in
      switch link.kind {
      case .server: servers.first { $0.name == link.key }.map { ViewerBookmark(link: link, server: $0) }
      case .task: tasks.contains(link.key) ? ViewerBookmark(link: link) : nil
      case .file, .libraryItem, .trigger: ViewerBookmark(link: link)
      case .conversation, .page, .tab, .command: nil
      }
    }
    let bookmarkedServers = Set(bookmarked.compactMap(\.server?.name))

    return ViewerHomeContent(mods: modTabs.compactMap { item($0.id) }, bookmarked: bookmarked, servers: servers.filter { !bookmarkedServers.contains($0.name) })
  }

  /// What the transcripts showed and what the user opened, resolved when the start page or an item needs it.
  private var kept: [ViewerItem] {
    catchUp()
    return record.history.kept()
  }

  /// The transcript of `session` changed, so the kept items take it in when next read.
  func transcriptChanged(_ session: String) { staleTranscripts.insert(session) }

  /// Takes in what the changed transcripts of the window's conversations showed.
  private func catchUp() {
    guard !staleTranscripts.isEmpty else { return }

    for conversation in projectWindow.conversations { takeIn(conversation) }

    staleTranscripts = []
  }

  /// Takes in what the transcript of `conversation` showed, when it changed since last taken in. A conversation leaving the screen
  /// comes through here before its history is let go, which would otherwise list nothing.
  func takeIn(_ conversation: ConversationController) {
    guard let session = conversation.session, staleTranscripts.remove(session.id) != nil else { return }

    let source = ViewerTranscript(session: session.id, transcript: session.transcript, folder: conversation.folder)
    record.history.setShown(ViewerItems.shown(in: source), for: session.id)
  }

  /// Adds `entry` to what the user opened. False when the item is kept already.
  @discardableResult
  func keep(_ entry: ViewerEntry) -> Bool {
    catchUp()
    return record.history.keep(entry)
  }

  var servers: [ViewerServer] {
    projectWindow.servers.entries.compactMap { entry in
      guard let address = entry.address else { return nil }

      return ViewerServer(name: entry.name, address: address, isRunning: entry.isRunning)
    }
  }

  /// Shows what the start page lists now, while it is selected.
  func refreshHome() {
    if isOnScreen, tabs.isHomeSelected { viewController.refreshHome() }
  }

  /// Closes the tabs of files moved to the Trash, and of files inside a trashed folder, unless they hold unsaved edits.
  @objc private func filesRemoved(_ notification: Notification) {
    guard let removed = notification.object as? [URL] else { return }

    let paths = removed.map(\.standardizedFileURL.path)
    let gone = tabIds.filter { id in
      guard let item = item(id), item.kind == .file, drafts.unsaved(at: URL(filePath: item.address)) == nil else { return false }

      return paths.contains { item.address == $0 || item.address.hasPrefix($0 + "/") }
    }

    for id in gone { closeTab(id) }
  }

  /// A mod pin appears only in conversations whose mod roster contains the pane.
  private var availablePins: [ViewerEntry] { record.shownPins(hasPane: modPages.contains) }

  /// The ids of the pins the conversation shows, which lead the strip.
  var pinIds: [String] { availablePins.map(\.id) }

  /// Every tab in the strip's order: the pins, then the other open tabs.
  var tabIds: [String] {
    let pins = pinIds

    return pins + tabs.ids.filter { !pins.contains($0) }
  }

  func hasTab(_ id: String) -> Bool { tabIds.contains(id) }

  /// The strip's tabs, made from the open tabs and the pins.
  var tabGroup: TabGroup { tabs.group(pinned: pinIds, tab: tabItem(_:pinned:)) }

  func syncModTabs() {
    for (id, address) in modTabs where !modPages.contains(address) && !record.isPinned(id) {
      tabs.discard(id, pinned: pinIds)
      releaseTabContents(id, closingPane: false)
    }

    pinsChanged()
    update()
  }

  /// Takes in the pins the conversation shows now. A tab that is no longer a pin closes, or stays open as the first of the other tabs
  /// while it holds unsaved edits or is in `unpinned`, which the user just unpinned here. Either way it keeps the place it was pinned
  /// at unless it has its own. A tab that became a pin leaves the other tabs.
  private func pinsChanged(keeping unpinned: [String] = []) {
    let pins = availablePins
    let leaving = shownPins.filter { shown in !pins.contains { $0.id == shown.id } }

    for entry in leaving where record.history.place(for: entry.id) == nil { record.history.setPlace(entry) }

    let keeping = unpinned + leaving.map(\.id).filter { drafts.unsaved(at: item($0)?.fileURL) != nil }

    tabs.repin(from: shownPins.map(\.id), to: pins.map(\.id), keeping: keeping)

    for entry in leaving where !keeping.contains(entry.id) { releaseTabContents(entry.id, closingPane: false) }

    shownPins = pins
  }

  /// Brings the saved state and the view in line.
  func refresh() {
    let open = Set(tabIds)
    tabIcons = tabIcons.filter { open.contains($0.key) }
    reloadable = reloadable.filter { open.contains($0.key) }
    viewController.strip.editsSelectedTab = selected?.kind.isInternal != true

    save()
    viewController.refresh()

    if !isOnScreen || !tabs.isHomeSelected {
      homeObservation = nil
    } else if homeObservation == nil {
      let observation = HomeObservation()
      homeObservation = observation
      // The start page lists the project's pins and servers, which `home` reads.
      keepCurrent(observation) { [weak self] _ in self?.refreshHome() }
    }
  }

  func refreshPageMetadata(for id: String) {
    viewController.strip.group = tabGroup
    save()
    refreshHome()
  }

  /// A tab's or the start page's item: one the Viewer keeps, where its tab last was, or that place alone.
  func item(_ id: String) -> ViewerItem? {
    catchUp()
    return record.history.item(id, pin: record.pin(for: id))
  }

  /// A tab as the strip shows it: its item's title, address and icon, its unsaved edits, and its reload button.
  private func tabItem(_ id: String, pinned: Bool) -> TabItem {
    if id == ViewerTabs.homeId { return ViewerTabs.homeItem }

    guard let item = item(id) else { return TabItem(id: id, title: String(localized: .viewerUntitled), icon: .symbol("globe"), isPinned: pinned) }

    let runtime = services.applets

    if runtime.revision != reloadRevision {
      reloadable = [:]
      tabIcons = tabIcons.filter { $0.key.hasPrefix("file:") }
      reloadRevision = runtime.revision
    }

    let canReload = reloadable[id] ?? supportsReload(item)
    reloadable[id] = canReload
    let reload = String(localized: .viewerTabReload)
    let buttons = canReload ? [TabButton(id: "reload", symbol: "arrow.clockwise", label: reload, toolTip: withShortcut(reload, #selector(Viewer.reloadViewerPage(_:))))] : []
    var icon = TabItem.Icon.symbol(item.kind.symbolName)

    if item.kind == .file {
      let image = tabIcons[id] ?? NSWorkspace.shared.icon(forFile: item.address)
      tabIcons[id] = image
      icon = .image(image)
    }

    if item.kind == .web, let url = URL(string: item.address), url.isFileURL {
      let image = tabIcons[id] ?? NSWorkspace.shared.icon(forFile: url.path)
      tabIcons[id] = image
      icon = .image(image)
    }

    if item.kind == .applet, let image = tabIcons[id] ?? appletFolder(item).map({ AppletIcon.image(of: $0, points: 16) }) {
      tabIcons[id] = image
      icon = .image(image)
    }

    let title = item.label.isEmpty ? String(localized: .viewerUntitled) : item.label
    let isEdited = drafts.hasUnsaved && drafts.unsaved(at: item.fileURL) != nil

    return TabItem(id: id, title: title, icon: icon, toolTip: displayAddress(item.address), isEdited: isEdited, fieldText: displayAddress(item.address), buttons: buttons, isPinned: pinned)
  }

  // MARK: Window

  /// Brings back the window's saved tabs.
  private func restore() {
    if let state = record.restore() {
      livePages.restoreTabs(state.tabs.map(\.id))
      tabs.restore(state.tabs.map(\.id), selection: state.selection, pinned: pinIds)
    }

    openOnPinned()
  }

  /// A turn's end frees the pages its tools used, once no conversation of the window is running one.
  func finishDriving() {
    guard !projectWindow.conversations.contains(where: { $0.session?.isBusyInConversation == true }) else { return }

    pages.finishDriving()
  }

  /// A project with pinned tabs opens on the first of them instead of a start page that is the only other tab.
  private func openOnPinned() {
    let pins = pinIds
    guard tabs.ids == [ViewerTabs.homeId], let first = pins.first else { return }

    tabs.discard(ViewerTabs.homeId, pinned: pins)
    tabs.select(first)
  }

  /// Saves the tabs and any local addresses for the project's pins. A closed Viewer saves nothing, so the window's last tabs stay as it
  /// closed with them.
  private func save() {
    guard !isClosed else { return }

    record.save(tabs: tabs.ids, selection: tabs.selection) { item($0)?.entry }
  }

  /// A Viewer on screen loads the cold page it has selected, such as the one a relaunch brings back.
  func update() {
    guard !isClosed else { return }

    if isOnScreen, let selected, selected.kind != .file, shown == nil { return present(selected.id) }

    refresh()
  }

  // MARK: Tabs

  /// Selects a tab, opening one when the item has none, loads its page when that has gone cold, and selects its file in the files
  /// sidebar. A folder opens in the Finder instead, or in the files sidebar when Finder may not show it. Without
  /// `selecting`, for a conversation off screen, the tab opens behind the one selected and is marked.
  func present(_ id: String, selecting: Bool = true) {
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
        let folder = URL(filePath: item.address)
        guard canReveal(folder) else { return projectWindow.revealInSidebar(folder) }

        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: item.address)])
        return
      }
    }

    // A tab keeps its place, so it shows even when the transcript that showed it is no longer loaded.
    if item.kind == .file || record.history.place(for: id) == nil { record.history.setPlace(item.entry) }

    guard selecting || id == selectedId else {
      if !hasTab(id) { tabs.open(id, selecting: false, pinned: pinIds) }

      tabs.markActivity(id)
      return refresh()
    }

    if hasTab(id) { tabs.select(id) } else { tabs.open(id, pinned: pinIds) }

    pages.activate(item)

    let file = item.kind == .file ? URL(filePath: item.address) : URL(string: item.address).flatMap { $0.isFileURL ? $0 : nil }

    if let file { projectWindow.files?.reveal(file) }

    pages.coolSpares()
    refresh()
  }

  /// Applies what the user did in the tab strip. A tab that leaves takes its pages with it.
  func handle(_ action: TabAction) {
    if case .select(let id) = action { return present(id) }

    if case .submit(let id, let text) = action {
      // A file's own path, submitted unchanged, would load the file as a page, and the shortened address of an item in a project made by
      // name alone leads nowhere.
      let isUnchanged = item(id).map { text == displayAddress($0.address) && ($0.kind == .file || text != $0.address) } ?? false
      if !isUnchanged { openTyped(text) }

      return viewController.focusContent()
    }

    if case .button(let id, "reload") = action, isVisible { return reload(id) }

    // Closing the start page as the last tab would only open it again, so it closes the Viewer.
    if case .close(ViewerTabs.homeId) = action, tabIds == [ViewerTabs.homeId] { return hide() }

    switch action {
    case .togglePin(let id):
      if record.isPinned(id) {
        record.unpin(id)
        pinsChanged(keeping: [id])
      } else if let entry = item(id)?.entry {
        record.pin(entry)
        pinsChanged()
      }

      update()
    case .move(let id, let destination):
      if record.isPinned(id) {
        record.movePin(id, to: destination, among: availablePins)
      } else {
        let index = max(pinIds.count, destination)
        change { $0.apply(.move(id, to: index), pinned: $1) }
      }
    case .close(let id):
      change(unpinning: id) { $0.apply(action, pinned: $1) }
    default:
      change { $0.apply(action, pinned: $1) }
    }
  }

  /// Changes the tabs, given the pins, first asking about unsaved files in the tabs the change closes. Closing the tab `pin` unpins
  /// it. When it asks, it returns the task that resolves to whether the change went ahead.
  @discardableResult
  func change(unpinning pin: String? = nil, _ mutate: @escaping (inout ViewerTabs, [String]) -> Void) -> Task<Bool, Never>? {
    var next = tabs
    mutate(&next, pinIds)
    let removing = tabIds.filter { !openIds(next, unpinning: pin).contains($0) }
    let unsaved = drafts.unsaved(at: removing.lazy.compactMap { self.item($0)?.fileURL })
    guard !unsaved.isEmpty else {
      applyTabs(next, unpinning: pin)
      return nil
    }

    return Task { [weak self] in
      guard let self, await drafts.confirmClosing(unsaved, in: window), !isClosed else { return false }

      var updated = tabs
      mutate(&updated, pinIds)
      let open = openIds(updated, unpinning: pin)

      if tabIds.contains(where: { !open.contains($0) && !removing.contains($0) }) {
        // A page can open while the sheet is up. Limit the close to the tabs that were there when it appeared.
        let confirmed = removing.filter { !open.contains($0) }
        updated = tabs

        for id in confirmed { updated.close(id, pinned: pinIds) }
      }

      applyTabs(updated, unpinning: pin)
      return true
    }
  }

  /// The tabs open once `next` takes the place of the tabs and the closed tab `pin` is unpinned.
  private func openIds(_ next: ViewerTabs, unpinning pin: String?) -> [String] { pinIds.filter { $0 != pin } + next.ids }

  private func applyTabs(_ next: ViewerTabs, unpinning pin: String?) {
    let open = openIds(next, unpinning: pin)
    let removed = tabIds.filter { !open.contains($0) }
    tabs = next

    for id in removed { releaseTabContents(id) }

    if let pin, removed.contains(pin) {
      record.unpin(pin)
      shownPins = availablePins
    }

    update()
  }

  private func releaseTabContents(_ id: String, closingPane: Bool = true) {
    if let url = item(id)?.fileURL { drafts.close(url) }

    if closingPane, let address = item(id).flatMap({ ModAddress($0.address) }) { modPages.closePane(address) }

    pages.close(for: id)
  }

  /// The folder of the applet a tab shows.
  func appletFolder(_ item: ViewerItem) -> URL? { MountAddress(item.address).flatMap(services.applets.folder(for:)) }

  func supportsReload(_ item: ViewerItem) -> Bool {
    guard item.kind == .applet else { return true }

    let runtime = services.applets
    return appletFolder(item).map { runtime.trust.approval(of: $0) == .on } ?? false
  }

  /// Reloads the page, mod drawing or file, or recompiles the applet.
  func reload(_ id: String) {
    guard let item = item(id), supportsReload(item) else { return }

    // An applet builds again also while its tab is cold.
    if item.kind == .applet, pages.mostRecent(for: id) == nil { present(id) }

    if let page = pages.mostRecent(for: id) { return page.reload() }

    guard id == selectedId, item.kind != .applet else { return }
    guard let url = item.fileURL else { return present(id) }

    drafts.reloadFile(url, tab: id)
  }

  /// Selects the next or previous tab, around the ends.
  func step(_ offset: Int) {
    tabs.cycle(offset, pinned: pinIds)

    if let selection = tabs.selection { present(selection) }
  }

  /// Closes the tabs and pages of the applet or web artifact with id `applet`.
  func closeApplet(_ applet: String) {
    let mountTabs = tabIds.filter { id in
      guard let item = item(id) else { return false }

      if item.kind == .webArtifact { return URL(string: item.address)?.host() == applet }

      return MountAddress(item.address)?.applet == applet
    }
    let pageIds = appletPages.loaded.filter { $0.loaded.id == applet }.map(\.itemId)

    for id in Set(mountTabs + pageIds) { closeTab(id) }
  }

  func closeTab(_ id: String) {
    guard hasTab(id) else {
      pages.close(for: id)
      return update()
    }

    handle(.close(id))
  }

  // MARK: Showing

  /// Shows a page or a file and brings the Viewer on screen, without taking the keyboard. What the user opens is kept. A `preview`
  /// file takes the preview tab, which the next preview replaces; a preview with unsaved edits stays instead. Without `selecting`, for
  /// a conversation off screen, the tab opens behind the one selected and the Viewer stays as it is.
  func show(_ target: ViewerTarget, preview: Bool = false, selecting: Bool = true) {
    switch target {
    case .page(let address):
      guard let url = BrowserAddress.url(from: address, in: folder) else { return NSSound.beep() }

      open(url, reloads: false, selecting: selecting)
      guard selecting else { return }
    case .file(let url, let place):
      var isFolder: ObjCBool = false

      // A folder Finder may not show goes to the files sidebar, with no tab.
      if !canReveal(url), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue { return projectWindow.revealInSidebar(url) }

      let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)

      if !hasTab(entry.id) { record.history.setPlace(entry) }

      keep(entry)

      guard selecting else { return present(entry.id, selecting: false) }

      revealing = place.map { (entry.id, $0) }

      guard preview else {
        tabs.open(entry.id, pinned: pinIds)
        present(entry.id)
        break
      }

      if let old = tabs.preview, drafts.unsaved(at: item(old)?.fileURL) != nil { tabs.keep(old) }

      let replaced = tabs.preview.flatMap { $0 == entry.id || hasTab(entry.id) ? nil : $0 }
      tabs.openPreview(entry.id, pinned: pinIds)

      if let replaced { releaseTabContents(replaced) }

      present(entry.id)
    }

    show()
  }

  /// Loads what was typed in the address field.
  func openTyped(_ text: String) {
    guard let url = BrowserAddress.url(from: text, in: folder) else { return NSSound.beep() }

    open(url, reloads: true)
  }

  /// Loads `url` for the user where its site already shows, in the blank page showing or in a new page, and selects it, or without
  /// `selecting` opens it behind the tab selected. The page it lands on is kept.
  private func open(_ url: URL, reloads: Bool, selecting: Bool = true) {
    switch ViewerItem.Kind(pageAddress: url.absoluteString) {
    case .applet:
      guard let address = MountAddress(url.absoluteString), let id = ViewerItems.pageId(url) else { return NSSound.beep() }

      let runtime = services.applets
      let title = item(id)?.title ?? (address.mount.isEmpty ? runtime.folder(for: address).map(runtime.name(of:)) : nil) ?? address.mount

      keep(ViewerEntry(id: id, address: url.absoluteString, title: title))
      return present(id, selecting: selecting)
    case .mod:
      guard let address = ModAddress(url.absoluteString), let id = ViewerItems.pageId(url) else { return NSSound.beep() }

      keep(ViewerEntry(id: id, address: url.absoluteString, title: item(id)?.title ?? address.pane))
      return present(id, selecting: selecting)
    case .web, .webArtifact, .file:
      livePages.show(url, reloads: reloads, selecting: selecting)
    }
  }

  /// Shows a file the start page renamed under its new name. What the user opened and the file's tab go there with it; what the
  /// transcript showed stays under the old path. A pinned file's pin follows it, in every Viewer of the project.
  private func showRenamed(_ url: URL, from source: URL) {
    let entry = ViewerEntry(id: ViewerItems.fileId(url), address: url.path)
    let pins = record.pins

    // A path under /private gets a different id once its file is gone, so the old item is found by the path it showed.
    let old = kept.first { $0.kind == .file && item($0.id)?.address == source.path }?.id ?? pins.first { $0.address == source.path }?.id

    if let old, drafts.unsaved(at: source) == nil {
      drafts.close(source)
      record.history.rename(old, to: entry)

      tabs.rename(old, to: entry.id, pinned: pinIds)

      // Every Viewer of the project swaps the old pin's tab for the new one.
      if pins.contains(where: { $0.id == old }) {
        record.replacePin(old, with: entry)
        pinsChanged()
      }
    }

    show(.file(url))
  }

  // MARK: Live pages

  /// Opens an applet's tab, titled with the tab's title, and brings the Viewer on screen. Without `selecting`, for a conversation off
  /// screen, the tab opens behind the one selected.
  func show(_ address: MountAddress, title: String, selecting: Bool = true) {
    let url = address.url
    guard let id = ViewerItems.pageId(url) else { return }

    keep(ViewerEntry(id: id, address: url.absoluteString, title: title))
    present(id, selecting: selecting)

    if selecting { show() }
  }

  /// Opens a mod pane's tab, titled with the pane's title. Selecting it brings the Viewer on screen.
  func show(_ pane: ModPane, selecting: Bool) {
    let url = ModAddress(plugin: pane.plugin, pane: pane.id).url
    guard let id = ViewerItems.pageId(url) else { return }

    keep(ViewerEntry(id: id, address: url.absoluteString, title: pane.title))
    guard selecting else {
      if !hasTab(id) { tabs.open(id, selecting: false, pinned: pinIds) }

      return refresh()
    }

    present(id)
    show()
  }

  /// A page needs a window to have a size, also while nobody looks.
  func prepareToShowPage() {
    guard !isPlaced else { return }

    isPlaced = true
    place()
  }

  /// A new blank page in a selected tab, or without `selecting` in a tab behind the one selected. `configuration` comes from WebKit
  /// when a page opens a window.
  @discardableResult
  func openPage(isUsers: Bool, configuration: WKWebViewConfiguration? = nil, selecting: Bool = true) -> LivePage {
    let page = livePages.open(itemId: nil, isUsers: isUsers, configuration: configuration)

    bring(page, selecting: selecting)
    return page
  }

  /// Selects a live page's tab, opening one for it, and shows the page. Without `selecting` the tab opens behind the one selected.
  func bring(_ page: LivePage, selecting: Bool = true) {
    pages.use(page)

    if item(page.itemId) == nil { record.history.setPlace(ViewerEntry(id: page.itemId, address: page.isBlank ? "" : page.url?.absoluteString ?? "", title: page.title)) }

    present(page.itemId, selecting: selecting)
  }

  /// The page the tools of `conversation` act on when they name no tab: the one in front while the conversation is on screen, else the
  /// live page its tools last used.
  func frontPage(for conversation: ConversationController) -> LivePage? {
    if conversation.isShown { return shownPage }

    return conversation.viewerFollower.page.flatMap { pages.contains($0) ? $0 : nil }
  }

  /// The tools of `conversation` are using the page, which keeps it live until the turn ends. A page in the background marks its tab.
  func drive(_ page: any ViewerTabPage, for conversation: ConversationController) {
    if let page = page as? LivePage { conversation.viewerFollower.page = page }

    pages.drive(page)

    guard page !== shown, !tabs.activity.contains(page.itemId), hasTab(page.itemId) else { return }

    tabs.markActivity(page.itemId)
    refresh()
  }

  /// The applet tab a tool names by its tab id, or the one in front when the tool names no tab and its conversation is on screen.
  func appletTab(_ id: String?, for conversation: ConversationController) -> AppletPage? {
    guard let id else { return conversation.isShown ? shownAppletPage : nil }

    return appletPages.page(withId: id)
  }

  func keepsItem(_ id: String) -> Bool { kept.contains { $0.id == id } }

  /// Closes a live page, as a tool or the page itself asks. Pages on one site share a tab, which closes only with the last of them.
  func close(_ page: LivePage) {
    guard pages.loaded.contains(where: { $0 !== page && $0.itemId == page.itemId }) else { return closeTab(page.itemId) }

    let wasShown = page === shown
    pages.close(page)

    if wasShown, let next = livePages.mostRecent(for: page.itemId) { bring(next) } else { refresh() }
  }

  /// The window is closing.
  func close() {
    isClosed = true
    homeObservation = nil
    // Something can keep the Viewer alive past its unowned window, so a later file removal post must not reach it.
    NotificationCenter.default.removeObserver(self)

    pages.close()
    viewController.stop()
    shelf?.close()
  }
}
