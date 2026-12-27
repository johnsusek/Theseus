import AppKit
import ConversationKit
import FolderKit
import Quartz
import TheseusCore
import TheseusUI

/// The start page: the conversation's mod panes and the project's bookmarks and servers, as icons with one line under them in a
/// section each, sized by the slider at the bottom right. Icons select like Finder's, a marquee included; a double click opens the item
/// in a tab, Return opens every selected one, and Space shows the selected files in Quick Look, which follows the selection.
final class ViewerHome: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private enum Entry {
    case bookmark(ViewerBookmark)
    case item(ViewerItem)
    case server(ViewerServer)
  }

  private static let inset = 12.0
  private static let barHeight = 28.0

  private(set) var settings = FolderIconViewSettings(iconSize: ViewerHomeSettings.shared.iconSize, iconSpacing: 25, textSize: 11)

  var onChoose: (String) -> Void = { _ in }
  /// A server by its name, to open its page or start it.
  var onServer: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  var menuForServer: (String) -> NSMenu? = { _ in nil }
  var onBookmark: (ItemLink) -> Void = { _ in }
  var menuForBookmark: (ItemLink) -> NSMenu? = { _ in nil }
  /// The folder of the applet an item shows.
  var appletFolder: (ViewerItem) -> URL? = { _ in nil }
  let collection = IconCollectionView()
  private let scroll = NSScrollView()
  private let placeholder = ViewerPlaceholder()
  private let sizeSlider = NSSlider()
  private let flow = NSCollectionViewFlowLayout()
  private var content = ViewerHomeContent()
  /// Each listed applet's look by entry key. Its manifest picks it, and `content` does not hold that, so a changed look reloads too.
  private var appletLooks: [String: AppletIcon.Look] = [:]
  private var sections: [(title: String, entries: [Entry])] = []
  let panelControl = QuickLook()
  private var version = -1
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)

    flow.scrollDirection = .vertical
    flow.minimumLineSpacing = 0
    flow.minimumInteritemSpacing = 0
    collection.collectionViewLayout = flow
    collection.register(IconGridItem.self, forItemWithIdentifier: IconGridItem.identifier)
    collection.register(IconGridHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: IconGridHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.allowsMultipleSelection = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(ViewerTabs.homeItem.title)
    collection.onDoubleClick = { [unowned self] index in open(entry(at: index)) }
    collection.onOpen = { [unowned self] in
      // The entries are read first, since opening one can rebuild the sections.
      let entries = collection.selectionIndexPaths.sorted().map(entry(at:))

      for entry in entries { open(entry) }
    }
    collection.onSpace = { [unowned self] in panelControl.toggle(from: collection) }
    panelControl.items = { [unowned self] in collection.selectionIndexPaths.compactMap { preview(of: entry(at: $0)) } }
    panelControl.sourceFrame = { [unowned self] _ in
      guard let index = collection.selectionIndexPaths.first, let window, let cell = collection.item(at: index) else { return nil }

      return window.convertToScreen(cell.view.convert(cell.view.bounds, to: nil))
    }
    panelControl.onKey = { [unowned self] event in collection.keyDown(with: event) }
    collection.menuForItem = { [unowned self] index in
      switch entry(at: index) {
      case .bookmark(let bookmark): return menuForBookmark(bookmark.link)
      case .item(let item): return menuForItem(item.id)
      case .server(let server): return menuForServer(server.name)
      }
    }
    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none

    placeholder.show(symbol: "square.grid.2x2", title: String(localized: .viewerEmpty))
    sizeSlider.minValue = FolderIconViewSettings.iconSizeRange.lowerBound
    sizeSlider.maxValue = FolderIconViewSettings.iconSizeRange.upperBound
    sizeSlider.controlSize = .small
    sizeSlider.target = self
    sizeSlider.action = #selector(sliderMoved(_:))
    sizeSlider.toolTip = String(localized: .viewerIconSize)
    sizeSlider.setAccessibilityLabel(String(localized: .viewerIconSize))

    for view in [scroll, sizeSlider, placeholder] as [NSView] { addSubview(view) }

    keepCurrent(self) { $0.resizeIcons(ViewerHomeSettings.shared.iconSize) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerHome is built in code") }

  override func layout() {
    super.layout()
    scroll.frame = NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(0, bounds.height - Self.barHeight))
    sizeSlider.frame = NSRect(x: bounds.width - 108, y: (Self.barHeight - 16) / 2, width: 96, height: 16)
    placeholder.frame = bounds
  }

  func show(_ content: ViewerHomeContent, thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    let looks = appletLooks(in: content)
    guard version < 0 || content != self.content || looks != appletLooks else { return refreshThumbnails() }

    // A reload drops the selection, so the icons selected go by what they show and are selected again where they land.
    let selected = Set(collection.selectionIndexPaths.filter { sections.indices.contains($0.section) && sections[$0.section].entries.indices.contains($0.item) }.map { key(of: entry(at: $0)) })
    self.content = content
    appletLooks = looks
    version = thumbnails.version
    sections = [
      (String(localized: .viewerHomeMods), content.mods.map(Entry.item)),
      (String(localized: .menuBookmarks), content.bookmarked.map(Entry.bookmark)),
      (String(localized: .viewerHomeServers), content.servers.map(Entry.server))
    ].filter { !$0.entries.isEmpty }
    collection.reloadData()
    placeholder.isHidden = !sections.isEmpty
    sizeSlider.isHidden = sections.isEmpty
    guard !selected.isEmpty else { return }

    var kept: Set<IndexPath> = []

    for (section, listed) in sections.enumerated() {
      for (item, entry) in listed.entries.enumerated() where selected.contains(key(of: entry)) { kept.insert(IndexPath(item: item, section: section)) }
    }

    collection.selectionIndexPaths = kept

    if kept.count != selected.count { panelControl.refresh() }
  }

  func refreshThumbnails() {
    guard let thumbnails, thumbnails.version != version else { return }

    version = thumbnails.version

    for index in collection.indexPathsForVisibleItems() {
      guard let cell = collection.item(at: index) as? IconGridItem else { continue }

      configure(cell, at: index)
    }
  }

  /// What tells an entry apart from the others across reloads.
  private func key(of entry: Entry) -> String {
    switch entry {
    case .bookmark(let bookmark): "bookmark/" + bookmark.link.id
    case .item(let item): "item/" + item.id
    case .server(let server): "server/" + server.name
    }
  }

  /// The look of each applet the content lists, by entry key.
  private func appletLooks(in content: ViewerHomeContent) -> [String: AppletIcon.Look] {
    let bookmarks = content.bookmarked.compactMap { bookmark -> (String, URL)? in
      let folder = URL(filePath: bookmark.link.key)
      guard bookmark.link.kind == .libraryItem, Library.Item.isApplet(folder) else { return nil }

      return (key(of: .bookmark(bookmark)), folder)
    }
    let items = content.mods.filter { $0.kind == .applet }.compactMap { item in appletFolder(item).map { (key(of: .item(item)), $0) } }

    return Dictionary(bookmarks + items) { first, _ in first }.mapValues(AppletIcon.look(of:))
  }

  @objc private func sliderMoved(_ sender: NSSlider) {
    let size = sender.doubleValue.rounded()
    guard size != ViewerHomeSettings.shared.iconSize else { return }

    ViewerHomeSettings.shared.iconSize = size
  }

  /// Draws the icons at the size every start page shares, keeping the selection and the cells that show.
  private func resizeIcons(_ size: Double) {
    settings = FolderIconViewSettings(iconSize: size, iconSpacing: settings.iconSpacing, textSize: settings.textSize)
    sizeSlider.doubleValue = size
    flow.itemSize = NSSize(width: settings.itemWidth, height: settings.itemHeight)

    for index in collection.indexPathsForVisibleItems() {
      if let cell = collection.item(at: index) as? IconGridItem { configure(cell, at: index) }
    }
  }

  private func entry(at index: IndexPath) -> Entry { sections[index.section].entries[index.item] }

  private func open(_ entry: Entry) {
    switch entry {
    case .bookmark(let bookmark): onBookmark(bookmark.link)
    case .item(let item): onChoose(item.id)
    case .server(let server): onServer(server.name)
    }
  }

  /// What Quick Look shows for an entry: a file, not a page.
  private func preview(of entry: Entry) -> (any QLPreviewItem)? {
    switch entry {
    case .bookmark(let bookmark): bookmark.link.kind == .file ? URL(filePath: bookmark.link.key) as NSURL : nil
    case .item(let item): item.kind == .file ? URL(filePath: item.address) as NSURL : nil
    case .server: nil
    }
  }

  /// Selects the item's icon and shows it in Quick Look.
  func quickLook(_ id: String) {
    guard let index = indexPath(of: id) else { return NSSound.beep() }

    collection.selectionIndexPaths = [index]
    panelControl.show(from: collection)
  }

  /// Where an item's icon is while the start page shows, scrolled into view.
  private func indexPath(of id: String) -> IndexPath? {
    let index = sections.indices.lazy.compactMap { section in
      self.sections[section].entries.firstIndex { entry in
        switch entry {
        case .item(let item): item.id == id
        case .bookmark(let bookmark): bookmark.link.kind == .file && ViewerItems.fileId(URL(filePath: bookmark.link.key)) == id
        case .server: false
        }
      }.map { IndexPath(item: $0, section: section) }
    }.first
    guard !isHiddenOrHasHiddenAncestor, let index else { return nil }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    collection.layoutSubtreeIfNeeded()
    return index
  }

  /// The item's icon cell, scrolled into view, while the start page shows.
  func cell(for id: String) -> IconGridItem? { indexPath(of: id).flatMap { collection.item(at: $0) as? IconGridItem } }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { panelControl.refresh() }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { panelControl.refresh() }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].entries.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: IconGridItem.identifier, for: indexPath)

    if let cell = item as? IconGridItem { configure(cell, at: indexPath) }

    return item
  }

  private func configure(_ cell: IconGridItem, at index: IndexPath) {
    let listed = entry(at: index)
    let look = appletLooks[key(of: listed)]

    switch listed {
    case .bookmark(let bookmark):
      guard let thumbnails else { return }

      let link = bookmark.link

      if let server = bookmark.server { return cell.show(name: server.name, icon: thumbnails.icon(for: server.item, width: settings.iconSize, placeholder: server.isRunning ? nil : "play.fill"), toolTip: server.address, settings: settings) }

      guard link.kind != .file else {
        let file = ViewerItem(id: ViewerItems.fileId(URL(filePath: link.key)), origin: .opened, address: link.key)
        return cell.show(name: file.label, icon: thumbnails.icon(for: file, width: settings.iconSize), toolTip: displayAddress(link.key), settings: settings)
      }

      if let look { return cell.show(name: link.title, icon: AppletIcon.image(look, points: settings.iconSize), toolTip: displayAddress(link.key), settings: settings) }

      let symbol = switch link.kind {
      case .libraryItem: SidebarKind.library.symbol
      case .trigger: SidebarKind.triggers.symbol
      default: SidebarKind.run.symbol
      }
      let card = ViewerItem(id: "bookmark:" + link.id, origin: .opened, address: link.key)
      cell.show(name: link.title, icon: thumbnails.icon(for: card, width: settings.iconSize, placeholder: symbol), toolTip: displayAddress(link.key), settings: settings)
    case .item(let item):
      if let look { return cell.show(name: item.label, icon: AppletIcon.image(look, points: settings.iconSize), toolTip: displayAddress(item.address), settings: settings) }

      guard let thumbnails else { return }

      let placeholder = item.kind == .mod ? item.kind.symbolName : nil
      cell.show(name: item.label, icon: thumbnails.icon(for: item, width: settings.iconSize, placeholder: placeholder), toolTip: displayAddress(item.address), settings: settings)
    case .server(let server):
      if let thumbnails { cell.show(name: server.name, icon: thumbnails.icon(for: server.item, width: settings.iconSize, placeholder: server.isRunning ? nil : "play.fill"), toolTip: server.address, settings: settings) }
    }
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: IconGridHeader.identifier, for: indexPath)

    (header as? IconGridHeader)?.title.stringValue = sections[indexPath.section].title
    return header
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: collectionView.bounds.width, height: IconGridHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }

  // MARK: Quick Look

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.end(panel) } }
}
