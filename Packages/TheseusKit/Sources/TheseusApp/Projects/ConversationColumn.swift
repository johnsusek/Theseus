import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The table's columns, in their first order. The raw value is the column identifier.
@MainActor
enum ConversationColumn: String, CaseIterable {
  case title, status, project, activity, tasks, context, branch, worktree, updated

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .title: String(localized: .projectsColumnConversation)
    case .status: String(localized: .projectsColumnStatus)
    case .project: String(localized: .projectsColumnProject)
    case .activity: String(localized: .projectsColumnActivity)
    case .tasks: String(localized: .projectsColumnTasks)
    case .context: String(localized: .projectsColumnContext)
    case .branch: String(localized: .projectsColumnBranch)
    case .worktree: String(localized: .projectsColumnWorktree)
    case .updated: String(localized: .projectsColumnUpdated)
    }
  }

  /// The narrowest width, which a column starts at; the table then widens Conversation and Activity to fill itself.
  var width: (minimum: Double, fills: Bool) {
    switch self {
    case .title: (160, true)
    case .activity: (160, true)
    case .status, .tasks, .context: (56, false)
    case .project, .branch, .worktree: (80, false)
    case .updated: (100, false)
    }
  }

  /// Hidden until the header's menu shows it.
  var startsHidden: Bool { self == .context || self == .branch }

  /// Whether the header's menu shows and hides it. Conversation always shows; Project shows while the table lists several projects
  /// without grouping by project.
  var isOptional: Bool { self != .title && self != .project }

  /// The order a click on the header sorts by.
  var order: SidebarStyle.Order? {
    switch self {
    case .title: .title
    case .status: .attention
    case .updated: .lastActive
    default: nil
    }
  }

  /// The cell for the column's rows.
  func makeCell() -> NSView {
    switch self {
    case .title: NameCellView()
    case .activity: ActivityCellView()
    default: TextCellView()
    }
  }

  /// Shows a group's name and what its conversations wait on; Worktree shows a project's folder.
  func configure(_ view: NSView, group: ProjectsGroup) {
    switch self {
    case .title: (view as? NameCellView)?.show(title: group.title, mark: group.mark)
    case .activity: (view as? ActivityCellView)?.show(ConversationTally(group.sessions).text, request: nil)
    case .worktree:
      let folder = group.project.map { ($0.path.path as NSString).abbreviatingWithTildeInPath }
      (view as? TextCellView)?.show(folder ?? "", tip: folder)
    default: (view as? TextCellView)?.show("")
    }
  }

  /// Shows a conversation's value for the column. Tasks and Context are known only while the conversation runs here.
  func configure(_ view: NSView, session: Session) {
    switch self {
    case .title: (view as? NameCellView)?.show(title: session.rowTitle, mark: SessionMark(session)?.mark, isPinned: session.isPinned)
    case .status: (view as? TextCellView)?.show(SidebarStatus(session).title)
    case .project: (view as? TextCellView)?.show(session.project?.name ?? "")
    case .activity: (view as? ActivityCellView)?.show(session.activityText, request: session.request, of: session)
    case .tasks:
      let tasks = session.live?.taskList.tasks ?? []
      let done = tasks.filter { $0.status == .completed }.count
      (view as? TextCellView)?.show(tasks.isEmpty ? "" : String(localized: .projectsTasksDone(done: done, total: tasks.count)))
    case .context:
      let usage = session.live?.contextUsage
      let meter = ContextMeter(used: usage?.totalTokens ?? 0, max: usage?.maxTokens ?? 0)
      (view as? TextCellView)?.show(meter.max > 0 ? meter.fraction.formatted(.percent.precision(.fractionLength(0))) : "", tip: meter.max > 0 ? meter.tooltip() : nil)
    case .branch: (view as? TextCellView)?.show(session.gitBranch ?? "", tip: session.gitBranch)
    case .worktree: (view as? TextCellView)?.show(session.worktree ?? "", tip: session.worktree)
    case .updated: (view as? TextCellView)?.show(updatedText(session.lastActive, now: .now))
    }
  }
}

extension SidebarStyle.Order {
  /// Whether the header's arrow points up for this order run forwards: names A to Z and attention most urgent first point up,
  /// dates newest first point down.
  var isAscending: Bool { self == .title || self == .attention }
}

extension ProjectsGrouping {
  var title: String {
    switch self {
    case .project: String(localized: .projectsGroupingProject)
    case .none: SidebarStyle.Grouping.none.title
    case .date: SidebarStyle.Grouping.date.title
    case .status: SidebarStyle.Grouping.status.title
    }
  }
}

extension ProjectsGroup {
  /// A project's folder, a status's symbol, or a calendar.
  @MainActor var mark: Mark {
    switch kind {
    case .project: Mark(symbol: "folder")
    case .status(let status): Mark(symbol: status.symbol)
    case .date: Mark(symbol: "calendar")
    }
  }
}

extension SidebarStatus {
  var symbol: String {
    switch self {
    case .waiting: "exclamationmark.triangle"
    case .working: "circle.dotted"
    case .unread: "circle.fill"
    case .idle: "moon.zzz"
    }
  }
}

extension ConversationTally {
  /// "2 waiting, 3 working, 1 unread", or empty when nothing needs a look.
  var text: String {
    var parts: [String] = []

    if waiting > 0 { parts.append(String(localized: .projectsTallyWaiting(count: waiting))) }

    if working > 0 { parts.append(String(localized: .projectsTallyWorking(count: working))) }

    if unread > 0 { parts.append(String(localized: .projectsTallyUnread(count: unread))) }

    return parts.formatted(.list(type: .and, width: .narrow))
  }
}
