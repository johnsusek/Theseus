import AppKit
import FolderKit
import Quartz

/// Where a Gallery item is in the transcript: on screen at a rect, or off one of its edges.
enum GalleryPlace {
  case onScreen(CGRect)
  case above, below
}

/// The Gallery: the images a conversation's tools returned and its prompts attached, and the pages and files its transcript showed,
/// as an icon grid in the transcript's place. A click or Space shows Quick Look over every item in grid order, a double click or
/// Return goes back to the item in the transcript, and Escape goes back to where the transcript was.
final class GalleryView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  static let settings = FolderIconViewSettings(iconSize: 96, iconSpacing: 25, textSize: 11)
  private static let inset = 12.0
  private static let barHeight = 36.0

  var onJump: (GalleryItem) -> Void = { _ in }
  var onClose: () -> Void = {}
  let collection = ViewerCollectionView()
  let grouping = NSPopUpButton(frame: .zero, pullsDown: false)
  private let scroll = NSScrollView()
  private let placeholder = ViewerPlaceholder()
  private(set) var items: [GalleryItem] = []
  private var sections: [(title: String, items: [GalleryItem])] = []
  private var images: [String: NSImage] = [:]
  private weak var thumbnails: ViewerThumbnails?
  /// What Quick Look steps through, in grid order.
  fileprivate var previews: [(item: GalleryItem, url: URL)] = []

  /// Space kept clear under the last row, for the prompt field.
  var bottomInset = 0.0 {
    didSet { scroll.contentInsets.bottom = bottomInset }
  }

  init() {
    super.init(frame: .zero)

    let layout = NSCollectionViewFlowLayout()
    layout.itemSize = NSSize(width: Self.settings.itemWidth, height: Self.settings.itemHeight)
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    collection.collectionViewLayout = layout
    collection.register(ViewerIconItem.self, forItemWithIdentifier: ViewerIconItem.identifier)
    collection.register(ViewerSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ViewerSectionHeader.identifier)
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.backgroundColors = [.clear]
    collection.setAccessibilityLabel(String(localized: .toolbarGallery))
    collection.onClick = { [unowned self] index in
      if NSApp.currentEvent?.clickCount == 2 { return onJump(item(at: index)) }

      quickLook(item(at: index))
    }
    collection.onOpen = { [unowned self] event in
      guard let index = collection.selectionIndexPaths.first else { return }

      guard event.keyCode == 49 else { return onJump(item(at: index)) }

      // Space shows Quick Look, or closes it again.
      if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible == true, QLPreviewPanel.shared()?.dataSource === self { return closeQuickLook() }

      quickLook(item(at: index))
    }

    scroll.documentView = collection
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.horizontalScrollElasticity = .none
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets.top = Self.barHeight

    grouping.addItems(withTitles: [String(localized: .galleryGroupNone), String(localized: .galleryGroupSource), String(localized: .galleryGroupKind)])
    grouping.selectItem(at: GalleryGrouping.allCases.firstIndex(of: .saved) ?? 0)
    grouping.controlSize = .small
    grouping.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    grouping.target = self
    grouping.action = #selector(regroup(_:))
    grouping.sizeToFit()

    placeholder.show(symbol: "square.grid.2x2", title: String(localized: .galleryEmpty))

    for view in [scroll, placeholder] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
    }

    grouping.autoresizingMask = [.minXMargin, .minYMargin]
    addSubview(grouping)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("GalleryView is built in code") }

  override func layout() {
    super.layout()
    grouping.setFrameOrigin(NSPoint(x: bounds.maxX - grouping.frame.width - Self.inset, y: bounds.maxY - (Self.barHeight + grouping.frame.height) / 2))
  }

  /// Escape, from the grid or anywhere under it, goes back to the transcript.
  override func cancelOperation(_ sender: Any?) { onClose() }

  func show(_ items: [GalleryItem], thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items else { return }

    self.items = items
    images = images.filter { image in items.contains { $0.id == image.key } }
    group()
  }

  /// Draws the items again after a file's thumbnail or a page's snapshot arrived.
  func thumbnailsChanged() {
    guard !isHidden else { return }

    collection.reloadItems(at: collection.indexPathsForVisibleItems())
  }

  @objc private func regroup(_ sender: NSPopUpButton) {
    GalleryGrouping.saved = GalleryGrouping.allCases[sender.indexOfSelectedItem]
    group()
  }

  private func group() {
    let titles: [GalleryItem.Source: LocalizedStringResource] = [.toolResult: .gallerySourceToolResults, .attached: .gallerySourceAttached, .previewed: .gallerySourcePreviewed, .shown: .gallerySourceShown, .sent: .gallerySourceSent]
    let kinds: [GalleryItem.Kind: LocalizedStringResource] = [.image: .galleryKindImages, .file: .galleryKindFiles, .page: .galleryKindPages]

    switch GalleryGrouping.saved {
    case .none:
      sections = [("", items)]
    case .source:
      sections = GalleryItem.Source.allCases.compactMap { source in titles[source].map { (String(localized: $0), items.filter { $0.source == source }) } }
    case .kind:
      sections = GalleryItem.Kind.allCases.compactMap { kind in kinds[kind].map { (String(localized: $0), items.filter { $0.kind == kind }) } }
    }

    sections = sections.filter { !$0.items.isEmpty }
    collection.reloadData()
    placeholder.isHidden = !items.isEmpty
    grouping.isHidden = items.isEmpty
  }

  private func item(at index: IndexPath) -> GalleryItem { sections[index.section].items[index.item] }

  private func indexPath(of id: String) -> IndexPath? {
    sections.indices.lazy.compactMap { section in self.sections[section].items.firstIndex { $0.id == id }.map { IndexPath(item: $0, section: section) } }.first
  }

  /// An item's picture: the image itself, a file's Quick Look thumbnail, or a page's card.
  func icon(for item: GalleryItem) -> NSImage {
    if let shown = item.shown, let thumbnails { return thumbnails.icon(for: shown, width: Self.settings.iconSize) }

    if let image = images[item.id] { return image }

    let image = item.image.flatMap { NSImage(data: $0.data) } ?? NSImage(size: NSSize(width: 1, height: 1))
    images[item.id] = image
    return image
  }

  // MARK: Flight

  /// Scrolls the grid to an item, so opening the Gallery shows what the transcript had on screen.
  func reveal(_ item: GalleryItem) {
    guard let index = indexPath(of: item.id) else { return }

    collection.layoutSubtreeIfNeeded()
    collection.scrollToItems(at: [index], scrollPosition: .centeredVertically)
  }

  /// Where each item on screen in the grid draws its picture, in this view's coordinates.
  func iconFrames() -> [String: CGRect] {
    layoutSubtreeIfNeeded()
    collection.layoutSubtreeIfNeeded()
    let visible = convert(scroll.contentView.bounds, from: scroll.contentView)
    var frames: [String: CGRect] = [:]

    for index in collection.indexPathsForVisibleItems() {
      guard let cell = collection.item(at: index) as? ViewerIconItem, let box = cell.cell.contentFrames.first else { continue }

      let item = item(at: index)
      let frame = convert(fitted(icon(for: item).size, in: box), from: cell.cell)

      if frame.intersects(visible) { frames[item.id] = frame }
    }

    return frames
  }

  /// The rect an image of `size` takes when scaled to fit `box` and centered in it, as the icon cell's image view draws it.
  private func fitted(_ size: NSSize, in box: CGRect) -> CGRect {
    guard size.width > 0, size.height > 0 else { return box }

    let scale = min(box.width / size.width, box.height / size.height)
    let width = size.width * scale
    let height = size.height * scale
    return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
  }

  // MARK: Quick Look

  private func quickLook(_ item: GalleryItem) {
    previews = sections.flatMap(\.items).compactMap { item in previewURL(of: item).map { (item, $0) } }
    guard let start = previews.firstIndex(where: { $0.item.id == item.id }), let panel = QLPreviewPanel.shared() else { return NSSound.beep() }

    window?.makeFirstResponder(collection)

    if panel.isVisible, panel.dataSource === self {
      panel.reloadData()
    } else {
      panel.makeKeyAndOrderFront(nil)
    }

    panel.currentPreviewItemIndex = start
  }

  /// Closes Quick Look while it shows the Gallery's items.
  func closeQuickLook() {
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else { return }

    panel.orderOut(nil)
  }

  private func previewURL(of item: GalleryItem) -> URL? {
    if let image = item.image { return image.previewURL }

    guard let shown = item.shown else { return nil }

    return shown.kind == .file ? URL(filePath: shown.address) : shown.picture?.previewURL
  }

  // MARK: Collection

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].items.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = item(at: indexPath)
    let cell = collectionView.makeItem(withIdentifier: ViewerIconItem.identifier, for: indexPath)
    let symbol = item.source == .attached ? "paperclip" : item.shown?.origin.symbol

    (cell as? ViewerIconItem)?.show(name: item.name, icon: icon(for: item), symbol: symbol, toolTip: item.shown?.address ?? item.name, settings: Self.settings)
    return cell
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ViewerSectionHeader.identifier, for: indexPath)

    (header as? ViewerSectionHeader)?.title.stringValue = sections[indexPath.section].title
    return header
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    NSSize(width: collectionView.bounds.width, height: sections[section].title.isEmpty ? 0 : ViewerSectionHeader.height)
  }

  func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    NSEdgeInsets(top: 0, left: Self.inset, bottom: Self.inset, right: Self.inset)
  }
}

extension GalleryView: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
  // Quick Look calls these on the main thread, though AppKit leaves them nonisolated.
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { !previews.isEmpty } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = self
      panel.delegate = self
    }
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
      previews = []
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previews.count }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previews[index].url as NSURL }

  /// Quick Look zooms from the item's icon and back to it.
  func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
    guard let url = item.previewItemURL, let preview = previews.first(where: { $0.url == url }), let frame = iconFrames()[preview.item.id], let window else { return .zero }

    return window.convertToScreen(convert(frame, to: nil))
  }

  func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
    guard let url = item.previewItemURL, let preview = previews.first(where: { $0.url == url }) else { return nil }

    return icon(for: preview.item)
  }
}
