import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A conversation's tile: its mark, title and pin, when it was updated, its project while the tiles span projects, and what it is
/// doing with the control that answers its request. The cells are the table's own.
final class ConversationTileView: NSBox {
  static let rowHeight = 22.0
  let name = NameCellView()
  let updated = TextCellView()
  let project = TextCellView()
  let activity = ActivityCellView()
  weak var session: Session?

  var isSelected = false {
    didSet {
      borderColor = isSelected ? .controlAccentColor : .separatorColor
      borderWidth = isSelected ? 2 : 1
    }
  }

  init() {
    super.init(frame: .zero)
    boxType = .custom
    cornerRadius = 8
    borderWidth = 1
    borderColor = .separatorColor
    fillColor = .controlBackgroundColor
    contentViewMargins = .zero

    let top = NSStackView(views: [name, updated])
    let stack = NSStackView(views: [top, project, activity])
    top.distribution = .fill
    updated.textField?.setContentHuggingPriority(.required, for: .horizontal)
    updated.textField?.setContentCompressionResistancePriority(.required, for: .horizontal)
    stack.orientation = .vertical
    stack.spacing = 2

    for row in [top, project, activity] as [NSView] {
      row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
      row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView = stack
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 6)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationTileView is built in code") }

  func show(_ session: Session, showsProject: Bool) {
    self.session = session
    ConversationColumn.title.configure(name, session: session)
    ConversationColumn.updated.configure(updated, session: session)
    ConversationColumn.project.configure(project, session: session)
    ConversationColumn.activity.configure(activity, session: session)
    project.isHidden = !showsProject
  }
}

final class ConversationTileItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("ConversationTile")
  let tile = ConversationTileView()

  override var isSelected: Bool {
    didSet { tile.isSelected = isSelected }
  }

  override func loadView() {
    view = tile
  }
}

/// A group's name and what its conversations wait on, over its tiles.
final class ConversationTilesHeader: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("ConversationTilesHeader")
  let name = NameCellView()
  let tally = TextCellView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    let row = NSStackView(views: [name, tally])
    tally.setContentHuggingPriority(.required, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.heightAnchor.constraint(equalToConstant: ConversationTileView.rowHeight)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationTilesHeader is built in code") }
}

/// Reports a double-click on a tile and asks for the context menu of the tile under the pointer.
private final class TilesCollectionView: NSCollectionView {
  var onDoubleClick: (IndexPath) -> Void = { _ in }
  var menuForTile: (IndexPath) -> NSMenu? = { _ in nil }

  override func mouseDown(with event: NSEvent) {
    super.mouseDown(with: event)
    guard event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }

    onDoubleClick(path)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }

    return menuForTile(path)
  }
}

/// The Projects window's conversations as tiles, under a header per group. Subagents follow their conversation.
final class ConversationTiles: NSViewController, ConversationList, NSCollectionViewDataSource, NSCollectionViewDelegate {
  private static let minimumTileWidth = 300.0
  private let collection = TilesCollectionView()
  private var sections: [(group: GroupRow?, sessions: [Session])] = []
  private var showsProject = false
  var onSelect: () -> Void = {}
  var onOpen: ([Session]) -> Void = { _ in }
  var onDelete: () -> Void = {}
  var menuItems: ([Session], [GroupRow]) -> [NSMenuItem] = { _, _ in [] }

  var selectedItems: [AnyObject] { collection.selectionIndexPaths.sorted().map { sections[$0.section].sessions[$0.item] } }
  var listedSessions: [Session] { sections.flatMap(\.sessions) }

  override func loadView() {
    collection.collectionViewLayout = makeLayout()
    collection.dataSource = self
    collection.delegate = self
    collection.isSelectable = true
    collection.allowsMultipleSelection = true
    collection.register(ConversationTileItem.self, forItemWithIdentifier: ConversationTileItem.identifier)
    collection.register(ConversationTilesHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: ConversationTilesHeader.identifier)
    collection.setAccessibilityLabel(String(localized: .projectsConversations))
    collection.onDoubleClick = { [unowned self] path in
      let session = sections[path.section].sessions[path.item]
      onOpen(collection.selectionIndexPaths.contains(path) ? selectedSessions : [session])
    }
    collection.menuForTile = { [unowned self] path in
      let session = sections[path.section].sessions[path.item]
      let menu = NSMenu()
      menu.items = menuItems(collection.selectionIndexPaths.contains(path) ? selectedSessions : [session], [])
      return menu
    }

    let scroll = NSScrollView()
    scroll.documentView = collection
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
  }

  /// As many columns as fit tiles at least `minimumTileWidth` wide, with a header over each group's tiles.
  private func makeLayout() -> NSCollectionViewLayout {
    NSCollectionViewCompositionalLayout { [unowned self] index, environment in
      let rows = showsProject ? 3.0 : 2.0
      let height = rows * ConversationTileView.rowHeight + (rows - 1) * 2 + 12 + 4
      let columns = max(1, Int(environment.container.effectiveContentSize.width / Self.minimumTileWidth))
      let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)))
      let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)), subitem: item, count: columns)
      group.interItemSpacing = .fixed(10)
      let section = NSCollectionLayoutSection(group: group)
      section.interGroupSpacing = 10
      section.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12)

      if index < sections.count, sections[index].group != nil {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(ConversationTileView.rowHeight + 8))
        section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(layoutSize: size, elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)]
      }

      return section
    }
  }

  /// Lists `rows`, groups or conversations, with what `nested` holds under them, keeping the conversations selected that stay.
  func show(_ rows: [AnyObject], nested: [ObjectIdentifier: [AnyObject]], showsProject: Bool) {
    loadViewIfNeeded()

    func sessions(_ items: [AnyObject]) -> [Session] {
      items.flatMap { item -> [Session] in
        guard let session = item as? Session else { return [] }

        return [session] + sessions(nested[ObjectIdentifier(session)] ?? [])
      }
    }

    let groups = rows.compactMap { $0 as? GroupRow }
    let shown: [(group: GroupRow?, sessions: [Session])] = groups.isEmpty ? [(nil, sessions(rows))] : groups.map { ($0, sessions(nested[ObjectIdentifier($0)] ?? [])) }
    let unchanged = showsProject == self.showsProject && shown.map { $0.group.map(ObjectIdentifier.init) } == sections.map { $0.group.map(ObjectIdentifier.init) }
      && shown.map { $0.sessions.map(ObjectIdentifier.init) } == sections.map { $0.sessions.map(ObjectIdentifier.init) }

    guard !unchanged else { return refreshCells() }

    let selected = selectedItems
    sections = shown
    self.showsProject = showsProject
    collection.reloadData()
    collection.selectionIndexPaths = paths(of: selected)
  }

  private func paths(of items: [AnyObject]) -> Set<IndexPath> {
    var found = Set<IndexPath>()

    for (index, section) in sections.enumerated() {
      for (position, session) in section.sessions.enumerated() where items.contains(where: { $0 === session }) { found.insert(IndexPath(item: position, section: index)) }
    }

    return found
  }

  func select(_ items: [AnyObject]) -> Bool {
    let found = paths(of: items)
    collection.selectionIndexPaths = found

    if let first = found.min() { collection.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge) }

    onSelect()
    return !found.isEmpty
  }

  func session(for control: NSView) -> Session? {
    var view: NSView? = control

    while let current = view, !(current is ConversationTileView) { view = current.superview }

    return (view as? ConversationTileView)?.session
  }

  func refreshCells() {
    for path in collection.indexPathsForVisibleItems() {
      guard let item = collection.item(at: path) as? ConversationTileItem else { continue }

      item.tile.show(sections[path.section].sessions[path.item], showsProject: showsProject)
    }

    for path in collection.indexPathsForVisibleSupplementaryElements(ofKind: NSCollectionView.elementKindSectionHeader) {
      guard let header = collection.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: path) as? ConversationTilesHeader else { continue }

      configure(header, path.section)
    }
  }

  private func configure(_ header: ConversationTilesHeader, _ section: Int) {
    guard let group = sections[section].group?.group else { return }

    ConversationColumn.title.configure(header.name, group: group)
    header.tally.show(ConversationTally(group.sessions).text)
  }

  override func keyDown(with event: NSEvent) {
    let key = event.specialKey

    if key == .carriageReturn || key == .enter, !selectedSessions.isEmpty { return onOpen(selectedSessions) }

    guard key == .delete || key == .deleteForward, !collection.selectionIndexPaths.isEmpty else { return super.keyDown(with: event) }

    onDelete()
  }

  // MARK: Collection

  func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }

  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].sessions.count }

  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: ConversationTileItem.identifier, for: indexPath)
    (item as? ConversationTileItem)?.tile.show(sections[indexPath.section].sessions[indexPath.item], showsProject: showsProject)
    return item
  }

  func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath) -> NSView {
    let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: ConversationTilesHeader.identifier, for: indexPath)

    if let header = view as? ConversationTilesHeader { configure(header, indexPath.section) }

    return view
  }

  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
    onSelect()
  }

  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
    onSelect()
  }
}
