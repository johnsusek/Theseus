import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A conversation's card: its mark, title and time, what it is doing, then its request with the controls that answer it, or else its
/// last prompt and closing text. Its tasks and its branch or worktree run along the bottom, after its project while the tiles span
/// projects.
final class ConversationTileView: NSView {
  static let height = 200.0
  private static let callout = NSFont.preferredFont(forTextStyle: .callout)
  private static let caption = NSFont.preferredFont(forTextStyle: .caption1)
  private let box = NSBox()
  private let ring = NSBox()
  private let mark = MarkView()
  private let title = NSTextField(wrappingLabelWithString: "")
  private let pin = MarkView(Mark(symbol: "pin.fill", tint: .tertiaryLabelColor, size: 10, label: String(localized: SidebarSection.pinnedTitle)))
  private let updated = NSTextField(labelWithString: "")
  private let activity = NSTextField(labelWithString: "")
  private let agents = NSTextField(labelWithString: "")
  private let request = NSTextField(wrappingLabelWithString: "")
  let answer = ActivityCellView()
  private let prompt = NSTextField(labelWithString: "")
  private let closing = NSTextField(wrappingLabelWithString: "")
  /// A button per choice of the last turn's `wrap_up` question.
  private let choices = NSStackView()
  private var shownChoices: [String] = []
  var onAnswer: (Session, String) -> Void = { _, _ in }
  private let meter = NSProgressIndicator()
  private let tasks = NSTextField(labelWithString: "")
  private let place = NSTextField(labelWithString: "")
  weak var session: Session?

  /// Selected draws the ring, in the accent color while the window is key.
  var selection: (isSelected: Bool, isEmphasized: Bool) = (false, false) {
    didSet {
      ring.isHidden = !selection.isSelected
      ring.borderColor = selection.isEmphasized ? .controlAccentColor : .secondaryLabelColor
    }
  }

  init() {
    super.init(frame: .zero)
    box.titlePosition = .noTitle
    ring.boxType = .custom
    ring.borderWidth = 2
    ring.cornerRadius = 8
    ring.fillColor = .clear
    ring.isHidden = true

    title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    title.maximumNumberOfLines = 2
    updated.font = Self.caption
    updated.textColor = .secondaryLabelColor
    activity.font = Self.callout
    activity.lineBreakMode = .byTruncatingTail
    agents.font = Self.callout
    agents.textColor = .secondaryLabelColor
    agents.lineBreakMode = .byTruncatingTail
    choices.spacing = 6
    choices.heightAnchor.constraint(equalToConstant: 22).isActive = true
    request.font = .monospacedSystemFont(ofSize: Self.callout.pointSize, weight: .regular)
    request.maximumNumberOfLines = 4
    prompt.font = NSFontManager.shared.convert(Self.callout, toHaveTrait: .italicFontMask)
    prompt.textColor = .secondaryLabelColor
    prompt.lineBreakMode = .byTruncatingTail
    closing.font = Self.callout
    closing.maximumNumberOfLines = 3
    meter.style = .bar
    meter.controlSize = .small
    meter.isIndeterminate = false
    meter.widthAnchor.constraint(equalToConstant: 40).isActive = true
    tasks.font = Self.caption
    tasks.textColor = .secondaryLabelColor
    place.font = Self.caption
    place.textColor = .secondaryLabelColor
    place.lineBreakMode = .byTruncatingMiddle

    for label in [title, request, closing] {
      label.cell?.truncatesLastVisibleLine = true
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    for label in [activity, agents, prompt, place] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

    updated.setContentCompressionResistancePriority(.required, for: .horizontal)
    updated.setContentHuggingPriority(.required, for: .horizontal)

    let header = NSStackView(views: [mark, title, pin, updated])
    let footer = NSStackView(views: [meter, tasks, NSView(), place])
    let spacer = NSView()
    let stack = NSStackView(views: [header, activity, agents, request, answer, prompt, closing, choices, spacer, footer])
    header.alignment = .firstBaseline
    header.spacing = 6
    header.distribution = .fill
    footer.spacing = 6
    footer.distribution = .fill
    spacer.setContentHuggingPriority(.init(1), for: .vertical)
    answer.heightAnchor.constraint(equalToConstant: 22).isActive = true
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.distribution = .fill
    stack.translatesAutoresizingMaskIntoConstraints = false

    for row in stack.arrangedSubviews { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

    for shown in [box, ring] {
      shown.translatesAutoresizingMaskIntoConstraints = false
      addSubview(shown)
      NSLayoutConstraint.activate([
        shown.topAnchor.constraint(equalTo: topAnchor),
        shown.bottomAnchor.constraint(equalTo: bottomAnchor),
        shown.leadingAnchor.constraint(equalTo: leadingAnchor),
        shown.trailingAnchor.constraint(equalTo: trailingAnchor)
      ])
    }

    box.contentView = stack
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationTileView is built in code") }

  func show(_ session: Session, showsProject: Bool) {
    let asked = session.request
    let taskList = session.live?.taskList.tasks ?? []
    let done = taskList.filter { $0.status == .completed }.count
    let running = session.children.filter { $0.agent != nil && $0.activityState == .working }.map(\.rowTitle)
    let question = asked == nil ? session.rowQuestion : nil
    self.session = session

    mark.show(SessionMark(session)?.mark)
    title.stringValue = session.rowTitle
    title.toolTip = tooltipText(session.rowTitle)
    pin.isHidden = !session.isPinned
    updated.stringValue = updatedText(session.lastActive, now: .now)
    activity.stringValue = session.activityText
    activity.textColor = asked == nil ? .secondaryLabelColor : .labelColor
    activity.isHidden = session.activityText.isEmpty
    agents.stringValue = String(localized: .projectsTileAgents(names: running.formatted(.list(type: .and, width: .narrow))))
    agents.isHidden = running.isEmpty
    request.attributedStringValue = asked.map { requestText($0, in: session) } ?? NSAttributedString()
    request.isHidden = asked == nil
    answer.show("", request: asked, of: session)
    answer.isHidden = asked == nil
    prompt.stringValue = SidebarCell.promptText(session)
    prompt.isHidden = asked != nil || prompt.stringValue.isEmpty
    closing.stringValue = question?.text ?? SidebarCell.closingText(session)
    closing.isHidden = asked != nil || closing.stringValue.isEmpty
    showChoices(question?.choices ?? [])
    meter.doubleValue = taskList.isEmpty ? 0 : Double(done) / Double(taskList.count) * 100
    meter.isHidden = taskList.isEmpty
    tasks.stringValue = taskList.isEmpty ? "" : String(localized: .projectsTasksDone(done: done, total: taskList.count))
    place.stringValue = [showsProject ? session.project?.name : nil, session.worktree ?? session.gitBranch].compactMap { $0 }.joined(separator: " \u{00B7} ")
  }

  /// Puts a button in the tile for each choice, enabled again for new choices.
  private func showChoices(_ shown: [String]) {
    choices.isHidden = shown.isEmpty
    guard shown != shownChoices else { return }

    shownChoices = shown
    choices.setViews(shown.map { title in
      let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
      button.controlSize = .small
      button.lineBreakMode = .byTruncatingTail
      button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      return button
    }, in: .leading)
  }

  @objc private func pressed(_ sender: NSButton) {
    guard let session else { return }

    // The question goes away once the answer lands; until then a second press would answer it twice.
    for case let button as NSButton in choices.views { button.isEnabled = false }

    onAnswer(session, sender.title)
  }

  /// What the request would do: a command, a file's content, a change with added lines green and removed lines red, or a question.
  private func requestText(_ asked: PermissionRequest, in session: Session) -> NSAttributedString {
    let font = request.font ?? Self.callout

    if RequestKind(asked) == .question { return NSAttributedString(string: asked.questions.first?.question ?? "", attributes: [.font: Self.callout]) }

    switch PermissionPrompt(asked, projectName: session.project?.name ?? "").body {
    case .diff(let lines, _):
      let text = NSMutableAttributedString()

      for (index, line) in lines.enumerated() {
        let color: NSColor = line.hasPrefix("+") ? .systemGreen : line.hasPrefix("-") ? .systemRed : .secondaryLabelColor
        text.append(NSAttributedString(string: (index > 0 ? "\n" : "") + line, attributes: [.font: font, .foregroundColor: color]))
      }

      return text
    case .code(let code, _): return NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
    case .markdown(let text), .text(let text): return NSAttributedString(string: text, attributes: [.font: Self.callout, .foregroundColor: NSColor.labelColor])
    }
  }
}

final class ConversationTileItem: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("ConversationTile")
  let tile = ConversationTileView()

  override var isSelected: Bool {
    didSet { tile.selection = (isSelected, view.window?.isKeyWindow == true) }
  }

  override func loadView() {
    view = tile
  }
}

/// A group's symbol and name over its tiles.
final class ConversationTilesHeader: NSView, NSCollectionViewElement {
  static let identifier = NSUserInterfaceItemIdentifier("ConversationTilesHeader")
  let mark = MarkView()
  let name = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    let row = NSStackView(views: [mark, name])
    name.font = .preferredFont(forTextStyle: .headline)
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor)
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
  private static let maximumTileWidth = 480.0
  private static let spacing = 12.0
  private let collection = TilesCollectionView()
  private var sections: [(group: GroupRow?, sessions: [Session])] = []
  private var showsProject = false
  var onSelect: () -> Void = {}
  var onOpen: ([Session]) -> Void = { _ in }
  var onDelete: () -> Void = {}
  var onAnswer: (Session, String) -> Void = { _, _ in }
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

    collection.backgroundColors = [.textBackgroundColor]
    followKey()

    let scroll = NSScrollView()
    scroll.documentView = collection
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
  }

  /// As many columns as fit tiles at least `minimumTileWidth` wide, each at most `maximumTileWidth`, with a header over each group's tiles.
  private func makeLayout() -> NSCollectionViewLayout {
    NSCollectionViewCompositionalLayout { [unowned self] index, environment in
      let width = environment.container.effectiveContentSize.width - 2 * Self.spacing
      let columns = max(1, Int((width + Self.spacing) / (Self.minimumTileWidth + Self.spacing)))
      let tileWidth = min(Self.maximumTileWidth, (width - Double(columns - 1) * Self.spacing) / Double(columns))
      let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(tileWidth), heightDimension: .absolute(ConversationTileView.height)))
      let rowWidth = Double(columns) * tileWidth + Double(columns - 1) * Self.spacing
      let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(rowWidth), heightDimension: .absolute(ConversationTileView.height)), subitem: item, count: columns)
      group.interItemSpacing = .fixed(Self.spacing)
      let section = NSCollectionLayoutSection(group: group)
      section.interGroupSpacing = Self.spacing
      section.contentInsets = NSDirectionalEdgeInsets(top: Self.spacing, leading: Self.spacing, bottom: Self.spacing, trailing: Self.spacing)

      if index < sections.count, sections[index].group != nil {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(28))
        let header = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: size, elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)
        header.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Self.spacing, bottom: 0, trailing: Self.spacing)
        section.boundarySupplementaryItems = [header]
      }

      return section
    }
  }

  /// Lists `rows`, groups or conversations, with what `nested` holds under them, keeping the conversations selected that stay.
  func show(_ rows: [AnyObject], nested: [ObjectIdentifier: [AnyObject]], showsProject: Bool) {
    loadViewIfNeeded()

    // Subagents show on their conversation's tile instead of their own.
    func sessions(_ items: [AnyObject]) -> [Session] {
      items.flatMap { item -> [Session] in
        guard let session = item as? Session, session.agent == nil else { return [] }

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

    header.mark.show(group.mark)
    header.name.stringValue = group.title
  }

  /// The selected tiles' rings follow the window in and out of key.
  private func followKey() {
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      Task { @MainActor [weak self] in
        for await note in NotificationCenter.default.notifications(named: name) {
          guard let self else { return }
          guard (note.object as? NSWindow) === view.window else { continue }

          for case let item as ConversationTileItem in collection.visibleItems() { item.tile.selection = (item.isSelected, name == NSWindow.didBecomeKeyNotification) }
        }
      }
    }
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
    if let tile = (item as? ConversationTileItem)?.tile {
      tile.onAnswer = { [unowned self] in onAnswer($0, $1) }
      tile.show(sections[indexPath.section].sessions[indexPath.item], showsProject: showsProject)
    }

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
