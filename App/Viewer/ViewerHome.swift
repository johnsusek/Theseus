import AppKit
import FolderKit
import Quartz
import TheseusCore
import TheseusUI

/// The start page: the project's pins and servers, what the transcript showed and linked to, the tabs open in the project's other
/// conversations, and the images its tools returned and its prompts attached, as icons with one line under them in a section each,
/// sized by the slider at the bottom right. Icons select like Finder's, a marquee included; a double click opens the item
/// in a tab, Return opens every selected one, and Space shows the selected files and images in Quick Look, which follows the selection.
final class ViewerHome: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  private enum Entry {
    case pin(ViewerPin)
    case item(ViewerItem)
    case server(ViewerServer)
    case image(ViewerImage)
  }

  private static let inset = 12.0
  private static let barHeight = 28.0

  private(set) var settings = FolderIconViewSettings(iconSize: ViewerHomeSettings.shared.iconSize, iconSpacing: 25, textSize: 11)

  var onChoose: (String) -> Void = { _ in }
  /// An image's file, to open in a tab.
  var onOpenImage: (URL) -> Void = { _ in }
  /// A server by its name, to open its page or start it.
  var onServer: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  var menuForServer: (String) -> NSMenu? = { _ in nil }
  var onPin: (ItemLink) -> Void = { _ in }
  var menuForPin: (ItemLink) -> NSMenu? = { _ in nil }
  let collection = ViewerCollectionView()
  private let scroll = NSScrollView()
  private let placeholder = ViewerPlaceholder()
  private let sizeSlider = NSSlider()
  private let flow = NSCollectionViewFlowLayout()
  private var content = ViewerHomeContent()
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
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
    collection.register(ViewerSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ViewerSectionHeader.identifier)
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
      case .pin(let pin): return menuForPin(pin.link)
      case .item(let item): return menuForItem(item.id)
      case .server(let server): return menuForServer(server.name)
      case .image: return imageMenu(at: index)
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
    guard version < 0 || content != self.content else { return refreshThumbnails() }

    // A reload drops the selection, so the icons selected go by what they show and are selected again where they land.
    let selected = Set(collection.selectionIndexPaths.filter { sections.indices.contains($0.section) && sections[$0.section].entries.indices.contains($0.item) }.map { key(of: entry(at: $0)) })
    self.content = content
    version = thumbnails.version
    sections = [
      (String(localized: SidebarSection.pinnedTitle), content.pinned.map(Entry.pin)),
      (String(localized: .viewerHomeServers), content.servers.map(Entry.server)),
      (String(localized: .viewerHomeFromClaude), content.kept.filter(\.isFromClaude).map(Entry.item)),
      (String(localized: .viewerHomeLinked), content.kept.filter { $0.origin == .linked }.map(Entry.item)),
      (String(localized: .viewerHomeAttached), content.images.filter(\.isAttached).map(Entry.image)),
      (String(localized: .viewerHomeElsewhere), content.elsewhere.map(Entry.item)),
      (String(localized: .viewerHomeToolResults), content.images.filter { !$0.isAttached }.map(Entry.image))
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
      guard let cell = collection.item(at: index) as? ViewerIconItem else { continue }

      configure(cell, at: index)
    }
  }

  /// What tells an entry apart from the others across reloads.
  private func key(of entry: Entry) -> String {
    switch entry {
    case .pin(let pin): "pin/" + pin.link.id
    case .item(let item): "item/" + item.id
    case .server(let server): "server/" + server.name
    case .image(let image): "image/" + image.id
    }
  }

  /// Where an image's icon is now. A menu carries the image's id, since the sections can change while the menu is open.
  private func indexPath(ofImage id: String) -> IndexPath? {
    for (section, listed) in sections.enumerated() {
      let item = listed.entries.firstIndex { entry in if case .image(let image) = entry { image.id == id } else { false } }

      if let item { return IndexPath(item: item, section: section) }
    }

    return nil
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
      if let cell = collection.item(at: index) as? ViewerIconItem { configure(cell, at: index) }
    }
  }

  private func entry(at index: IndexPath) -> Entry { sections[index.section].entries[index.item] }

  private func open(_ entry: Entry) {
    switch entry {
    case .pin(let pin): onPin(pin.link)
    case .item(let item): onChoose(item.id)
    case .server(let server): onServer(server.name)
    case .image(let image):
      guard let url = ImagePreview(image.thumbnail, name: image.name).previewItemURL else { return NSSound.beep() }

      onOpenImage(url)
    }
  }

  /// An image's menu, whose items carry the image's id.
  private func imageMenu(at index: IndexPath) -> NSMenu? {
    guard case .image(let image) = entry(at: index) else { return nil }

    let menu = NSMenu()

    menu.items = [(LocalizedStringResource.viewerImageOpen, #selector(openImage(_:))), (.viewerImageQuickLook, #selector(quickLookImage(_:))), (.viewerImageCopy, #selector(copyImage(_:)))].map { title, action in
      let entry = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")

      entry.target = self
      entry.representedObject = image.id
      return entry
    }
    return menu
  }

  @objc private func openImage(_ sender: NSMenuItem) {
    guard let index = (sender.representedObject as? String).flatMap(indexPath(ofImage:)) else { return }

    open(entry(at: index))
  }

  /// Quick Look over the selection when the image is in it, or over the image alone.
  @objc private func quickLookImage(_ sender: NSMenuItem) {
    guard let index = (sender.representedObject as? String).flatMap(indexPath(ofImage:)) else { return }

    if !collection.selectionIndexPaths.contains(index) { collection.selectionIndexPaths = [index] }

    panelControl.show(from: collection)
  }

  @objc private func copyImage(_ sender: NSMenuItem) {
    guard let index = (sender.representedObject as? String).flatMap(indexPath(ofImage:)), case .image(let image) = entry(at: index), let picture = NSImage(data: image.thumbnail.data) else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([picture])
  }

  /// What Quick Look shows for an entry: a file or an image, not a page.
  private func preview(of entry: Entry) -> (any QLPreviewItem)? {
    switch entry {
    case .pin(let pin): pin.link.kind == .file ? URL(filePath: pin.link.key) as NSURL : nil
    case .item(let item): item.kind == .file ? URL(filePath: item.address) as NSURL : nil
    case .server: nil
    case .image(let image): ImagePreview(image.thumbnail, name: image.name)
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
      self.sections[section].entries.firstIndex { entry in if case .item(let item) = entry { item.id == id } else { false } }.map { IndexPath(item: $0, section: section) }
    }.first
    guard !isHiddenOrHasHiddenAncestor, let index else { return nil }

    collection.scrollToItems(at: [index], scrollPosition: .nearestHorizontalEdge)
    collection.layoutSubtreeIfNeeded()
    return index
  }

  /// The item's icon cell, scrolled into view, while the start page shows.
  func cell(for id: String) -> ViewerIconItem? { indexPath(of: id).flatMap { collection.item(at: $0) as? ViewerIconItem } }

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { panelControl.refresh() }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { panelControl.refresh() }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].entries.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)

    if let cell = item as? ViewerIconItem { configure(cell, at: indexPath) }

    return item
  }

  private func configure(_ cell: ViewerIconItem, at index: IndexPath) {
    switch entry(at: index) {
    case .pin(let pin):
      guard let thumbnails else { return }

      let link = pin.link

      if let server = pin.server { return cell.show(name: server.name, icon: thumbnails.icon(for: server.item, width: settings.iconSize, placeholder: server.isRunning ? nil : "play.fill"), toolTip: server.address, settings: settings) }

      guard link.kind != .file else {
        let file = ViewerItem(id: ViewerItems.fileId(URL(filePath: link.key)), kind: .file, origin: .opened, address: link.key)
        return cell.show(name: file.label, icon: thumbnails.icon(for: file, width: settings.iconSize), toolTip: link.key, settings: settings)
      }

      let symbol = switch link.kind {
      case .artifact: SidebarKind.artifacts.symbol
      case .trigger: SidebarKind.triggers.symbol
      default: SidebarKind.run.symbol
      }
      let card = ViewerItem(id: "pin:" + link.id, kind: .page, origin: .opened, address: link.key)
      cell.show(name: link.title, icon: thumbnails.icon(for: card, width: settings.iconSize, placeholder: symbol), toolTip: link.key, settings: settings)
    case .item(let item):
      if let thumbnails { cell.show(name: item.label, icon: thumbnails.icon(for: item, width: settings.iconSize), symbol: item.origin.symbol, toolTip: item.address, settings: settings) }
    case .server(let server):
      if let thumbnails { cell.show(name: server.name, icon: thumbnails.icon(for: server.item, width: settings.iconSize, placeholder: server.isRunning ? nil : "play.fill"), toolTip: server.address, settings: settings) }
    case .image(let image):
      if let icon = thumbnails?.icon(for: image) { cell.show(name: image.name, icon: icon, toolTip: image.name, settings: settings) }
    }
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ViewerSectionHeader.identifier, for: indexPath)

    (header as? ViewerSectionHeader)?.title.stringValue = sections[indexPath.section].title
    return header
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: collectionView.bounds.width, height: ViewerSectionHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }

  // MARK: Quick Look

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.end(panel) } }
}
