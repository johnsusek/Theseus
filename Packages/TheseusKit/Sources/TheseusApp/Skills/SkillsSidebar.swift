import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

extension SkillGrouping: MenuChoice {
  var title: String {
    switch self {
    case .none: SidebarStyle.Grouping.none.title
    case .source: String(localized: .skillsGroupingSource)
    }
  }
}

/// A command the user can run has a link, so it can be bookmarked; a skill only Claude can load has none.
extension Skill: SidebarRow {
  var linkKind: ItemLink.Kind? { userInvocable ? .command : nil }
  var linkKey: String { name }
  var linkTitle: String { title }
}

/// A project window's skills list: every skill a conversation in the project can use, as the CLI last reported them, grouped by where they come
/// from and narrowed by the filter text, with the project's bookmarked commands first under Bookmarks. A click shows the skill's file.
final class SkillsSidebar: SidebarListController<Skill>, SidebarList, LinkSource, NSMenuItemValidation {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("SkillCell")
  var onSelect: (URL) -> Void = { _ in }
  /// The window's session commands, which carry out a row's Add Bookmark.
  weak var linkTarget: AnyObject?
  private let project: URL
  private let bookmarks: BookmarkStore
  /// The names of the project's bookmarked commands, in bookmark order, when the rows were last listed.
  private var bookmarked: [String] = []
  /// A skill a bookmark asked to show, selected and opened once the catalog lists it.
  private var revealing: String?
  private var snapshot: SkillSnapshot?
  private var all: [Skill] = []
  /// The window's state, whose sidebar choices hold the list's grouping.
  private unowned let window: ProjectWindowState
  /// The catalog read in progress, cancelled by a newer one so an older catalog never lands last.
  private var reading: Task<Void, Never>?

  init(project: URL, window: ProjectWindowState, links: SidebarLinks) {
    self.project = project
    self.window = window
    bookmarks = links.bookmarks
    snapshot = SkillSnapshot.load(for: project)
    super.init(label: String(localized: .sidebarSkills), empty: String(localized: .skillsEmpty), opensOn: .selection, links: links, id: \.name)
    showsEmpty = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SkillsSidebar is built in code") }

  isolated deinit { reading?.cancel() }

  /// Takes the lists from the first running session that has reported both, and saves them when they changed. Called inside `keepCurrent`, so it
  /// runs again when a session starts or the CLI reports new commands or context usage.
  func follow(_ sessions: [LiveSession]) {
    let reported = sessions.lazy.compactMap { live -> SkillSnapshot? in
      guard live.isRunning, !live.commands.isEmpty, let skills = live.contextUsage?.skills else { return nil }

      return SkillSnapshot(loadable: skills.skillFrontmatter, commands: live.commands.map(SkillSnapshot.Command.init))
    }.first
    guard let reported, reported != snapshot else { return }

    snapshot = reported
    reported.save(for: project)
    reload()
  }

  var barContent: FilterBarContent? { FilterBarContent(sortMenu: sortMenu) }

  override var linkProject: URL? { project }

  /// Showing the list reads the catalog again, and follows the bookmarks while it shows.
  func activate(_ activation: SidebarActivation) {
    reload()
    followLinks(activation)
    keepCurrent(activation) { [weak self] _ in
      guard let self, commandBookmarks() != bookmarked else { return }

      relist()
    }
  }

  /// Selects the skill named `name` and shows its file, now or once the catalog lists it.
  func reveal(_ name: String) {
    revealing = name
    showRevealed()
  }

  private func showRevealed() {
    guard let name = revealing, let skill = all.first(where: { $0.name == name }) else { return }

    revealing = nil
    select(name, waits: true)
    open(skill)
  }

  /// The names of the project's command bookmarks, in bookmark order.
  private func commandBookmarks() -> [String] {
    let path = project.standardizedFileURL.path
    return bookmarks.bookmarks.filter { $0.kind == .command && $0.project == path }.map(\.key)
  }

  /// Reads the catalog again, frontmatter included, since the CLI may not report an edit inside a skill's file.
  private func reload() {
    reading?.cancel()
    guard let snapshot else { return show([]) }

    reading = Task { [weak self, project] in
      let skills = await Task.detached { SkillCatalog.skills(from: snapshot, project: project) }.value
      guard !Task.isCancelled else { return }

      self?.show(skills)
    }
  }

  private func show(_ skills: [Skill]) {
    showsEmpty = skills.isEmpty

    guard skills != all else { return showRevealed() }

    all = skills
    relist()
    showRevealed()
  }

  /// Group By, for the filter bar.
  private var sortMenu: NSMenu { sortAndGroupMenu(title: String(localized: .sidebarSortAndGroup), order: [], grouping: choiceItems(SkillGrouping.self, action: #selector(groupBy(_:)), target: self)) }

  @objc private func groupBy(_ sender: NSMenuItem) {
    guard let grouping = SkillGrouping(rawValue: sender.tag) else { return }

    window.skillGrouping = grouping
    relist()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(groupBy(_:)) { menuItem.state = menuItem.tag == window.skillGrouping.rawValue ? .on : .off }

    return true
  }

  private func title(of group: Skill.Group) -> String {
    switch group {
    case .project: String(localized: .skillsGroupProject)
    case .personal: String(localized: .skillsGroupPersonal)
    case .plugins: String(localized: .skillsGroupPlugins)
    case .synced: String(localized: .skillsGroupSynced)
    case .builtIn: String(localized: .skillsGroupBuiltIn)
    case .source(let raw): raw
    case .other: String(localized: .skillsGroupOther)
    }
  }

  /// The skills the filter text matches: the bookmarked commands under Bookmarks in bookmark order, then the rest under their source or
  /// sorted by title.
  override func sections() -> [Section] {
    bookmarked = commandBookmarks()
    let matched = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) || $0.description.localizedStandardContains(query) }
    let split = pinnedFirst(matched.filter(\.userInvocable), pinned: bookmarked, key: \.name)
    let marked = Set(split.pinned.map(\.name))
    let listed = matched.filter { !marked.contains($0.name) }
    let top = split.pinned.isEmpty ? [] : [Section(String(localized: .skillsGroupBookmarks), rows: split.pinned)]

    guard window.skillGrouping == .source else {
      let rest = listed.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      return top + [Section(top.isEmpty ? nil : String(localized: .sidebarSkills), rows: rest)]
    }

    return top + Set(listed.map(\.group)).sorted().map { group in Section(title(of: group), rows: listed.filter { $0.group == group }) }
  }

  /// The skill's name over one line of description, and a mark when only the user or only Claude can use it.
  override func cell(for skill: Skill, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, showsBookmark: true) {
      let mark = NSImageView()
      mark.contentTintColor = .secondaryLabelColor
      mark.symbolConfiguration = NSImage.SymbolConfiguration(scale: .small)
      return mark
    }
    var symbol: String?
    var label: String?

    if skill.userInvocable && !skill.modelInvocable {
      symbol = "person"
      label = String(localized: .skillsOnlyYou)
    } else if skill.modelInvocable && !skill.userInvocable {
      symbol = "sparkles"
      label = String(localized: .skillsOnlyClaude)
    }

    cell.show(title: skill.title, subtitle: skill.description.split(whereSeparator: \.isNewline).joined(separator: " "))
    cell.toolTip = skill.description.isEmpty ? nil : skill.description
    cell.trailing?.isHidden = symbol == nil
    cell.trailing?.toolTip = label
    (cell.trailing as? NSImageView)?.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
    return cell
  }

  override func typeSelectTitle(of skill: Skill) -> String? { skill.title }

  override func lines(of skill: Skill) -> Int { 2 }

  override func menuItems(for skill: Skill) -> [NSMenuItem] {
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: skill.file == nil ? nil : #selector(revealInFinder(_:)), keyEquivalent: "")
    reveal.target = self
    reveal.representedObject = skill.file
    return [reveal] + linkItems(for: skill, target: linkTarget)
  }

  @objc private func revealInFinder(_ sender: NSMenuItem) {
    guard let file = sender.representedObject as? URL else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }

  override func open(_ skill: Skill) {
    guard let file = skill.file else { return }

    onSelect(file)
  }
}
