import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore
import TheseusStorage
@testable import TheseusUI

@MainActor
struct ProjectsModelTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  /// A project at `/tmp/<name>` whose sessions are named by their ids, last active `minutes` ago.
  func project(_ name: String, _ entries: [(id: String, minutes: Double)]) -> Project {
    let project = Project(path: URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory))
    project.sessions = entries.map { entry in
      let session = Session(id: entry.id, workingDirectory: project.path, updatedAt: now.addingTimeInterval(-entry.minutes * 60))
      session.appTitle = entry.id
      session.transcriptFile = project.path.appending(path: "\(entry.id).jsonl")
      session.project = project
      return session
    }
    return project
  }

  /// "group: a b" per group, or the ids alone when the table is flat.
  func rows(_ table: ProjectsTable) -> [String] {
    switch table.rows {
    case .flat(let sessions): sessions.map(\.id)
    case .grouped(let groups): groups.map { "\($0.title): " + $0.sessions.map(\.id).joined(separator: " ") }
    }
  }

  func table(_ projects: [Project], scope: URL? = nil, _ change: (inout ProjectsStyle) -> Void = { _ in }) -> ProjectsTable {
    var style = ProjectsStyle()
    change(&style)
    return projectsTable(projectsLayout(projects, showsArchived: style.showsArchived) { _ in true }, scope: scope, style: style, now: now)
  }

  @Test func listsProjectsByNameInTheSidebar() {
    let layout = projectsLayout([project("Zeta", [("z", 1)]), project("app", [("a", 1)]), project("beta", [("b", 2)])]) { _ in true }

    #expect(layout.projects.map(\.project.name) == ["app", "beta", "Zeta"])
  }

  @Test func aProjectMadeByNameListsWithNoConversations() {
    let made = Project(path: FolderlessProjects(recordsDirectory: AppPaths.support).directory.appending(path: "Trip"))

    #expect(projectsLayout([project("empty", []), made]) { _ in true }.projects.map(\.project.name) == ["Trip"])
    #expect(projectsLayout([made]) { _ in false }.projects.isEmpty)
  }

  @Test func groupsByProjectWithPinnedThenAttentionOrder() {
    let app = project("app", [("idle", 5), ("pinned", 60), ("working", 30), ("waiting", 40)])
    let quiet = project("quiet", [("q", 1)])
    app.sessions[1].isPinned = true
    app.sessions[2].owner = SessionOwner(pid: 1, status: "busy", entrypoint: nil)
    app.sessions[3].owner = SessionOwner(pid: 2, status: "waiting", entrypoint: nil)

    #expect(rows(table([quiet, app])) == ["app: pinned waiting working idle", "quiet: q"])
  }

  @Test func putsPinnedFirst() {
    let app = project("app", [("idle", 1), ("pinned", 5), ("waiting", 30)])
    app.sessions[1].isPinned = true
    app.sessions[2].owner = SessionOwner(pid: 2, status: "waiting", entrypoint: nil)

    #expect(rows(table([app], scope: app.path) { $0.order = .lastActive }) == ["pinned", "idle", "waiting"])
  }

  @Test func listsOneProjectFlat() {
    let app = project("app", [("a", 5), ("b", 1)])

    #expect(rows(table([app, project("other", [("o", 1)])], scope: app.path)) == ["b", "a"])
  }

  @Test func groupsByStatusAndDate() {
    let app = project("app", [("idle", 5), ("unread", 600), ("waiting", 40)])
    app.sessions[1].turnEndedAt = now
    app.sessions[2].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)

    #expect(rows(table([app]) { $0.grouping = .status }) == ["Waiting: waiting", "Unread: unread", "Idle: idle"])
  }

  @Test func groupsByDateNewestFirst() {
    let dated = table([project("app", [("old", 600), ("recent", 5), ("hour", 40)])]) { $0.grouping = .date }

    guard case .grouped(let groups) = dated.rows else {
      Issue.record("Not grouped")
      return
    }

    #expect(groups.map { $0.sessions.map(\.id) } == [["recent", "hour"], ["old"]])
  }

  @Test func reversesTheOrderAndTheProjectGroups() {
    let app = project("app", [("b", 1), ("a", 2)])
    let zoo = project("zoo", [("c", 3)])

    #expect(rows(table([app, zoo]) { $0.order = .title }) == ["app: a b", "zoo: c"])
    #expect(rows(table([app, zoo]) {
      $0.order = .title
      $0.isReversed = true
    }) == ["zoo: c", "app: b a"])
  }

  @Test func filterKeepsCheckedStatusesPinnedAndParentsOfKeptSubagents() {
    let app = project("app", [("idle", 1), ("pinned", 2), ("unread", 3), ("parent", 4), ("child", 5)])
    app.sessions[1].isPinned = true
    app.sessions[2].turnEndedAt = now
    app.sessions[4].parent = app.sessions[3]
    app.sessions[4].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    app.sessions[3].children = [app.sessions[4]]
    let filtered = table([app]) { $0.filter.isOn = true }
    let pinned = table([app]) {
      $0.filter.isOn = true
      $0.filter.keepsPinned = true
    }

    #expect(rows(filtered) == ["app: unread parent"])
    #expect(filtered.children[ObjectIdentifier(app.sessions[3])]?.map(\.id) == ["child"])
    #expect(rows(pinned) == ["app: pinned unread parent"])
  }

  @Test func filteredStatusGroupsFileAParentUnderItsKeptSubagent() {
    let app = project("app", [("unread", 3), ("parent", 4), ("child", 5)])
    app.sessions[0].turnEndedAt = now
    app.sessions[2].parent = app.sessions[1]
    app.sessions[2].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    app.sessions[1].children = [app.sessions[2]]
    let filtered = table([app]) {
      $0.filter.isOn = true
      $0.grouping = .status
    }

    #expect(rows(filtered) == ["Waiting: parent", "Unread: unread"])
  }

  @Test func leavesOutArchivedConversationsUnlessShownEmptyProjectsAndMissingFolders() {
    let app = project("app", [("kept", 5), ("archived", 1), ("blank", 2)])
    let archive = project("archive", [("old", 5)])
    let gone = project("gone", [("g", 5)])
    app.sessions[1].isArchived = true
    app.sessions[2].transcriptFile = nil
    archive.sessions[0].isArchived = true

    #expect(projectsLayout([app, archive, gone]) { $0.lastPathComponent != "gone" }.projects.map(\.project.name) == ["app"])
    #expect(rows(table([app, archive]) { $0.showsArchived = true }) == ["app: archived kept", "archive: old"])
  }

  @Test func nestsSubagentsUnderTheirConversationOldestFirst() {
    let app = project("app", [("parent", 5), ("late", 1), ("early", 3)])
    let parent = app.sessions[0]
    app.sessions[1].createdAt = now
    app.sessions[2].createdAt = now.addingTimeInterval(-600)

    for child in app.sessions.dropFirst() { child.parent = parent }

    parent.children = Array(app.sessions.dropFirst())
    let layout = projectsLayout([app]) { _ in true }

    #expect(layout.projects.map { $0.sessions.map(\.id) } == [["parent"]])
    #expect(layout.children[ObjectIdentifier(parent)]?.map(\.id) == ["early", "late"])
  }

  /// "group: a b" per sidebar group, or the names alone under no header.
  func list(_ projects: [Project], _ change: (inout ProjectsListStyle) -> Void = { _ in }) -> [String] {
    var style = ProjectsListStyle()
    change(&style)
    return projectsList(projectsLayout(projects) { _ in true }.projects, style: style, now: now).groups.map { group in
      (group.title.map { "\($0): " } ?? "") + group.projects.map(\.project.name).joined(separator: " ")
    }
  }

  @Test func ordersTheSidebarsProjects() {
    let projects = [project("app", [("a", 50)]), project("beta", [("b", 900), ("new", 1)]), project("zoo", [("z", 90)])]
    projects[2].sessions[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)

    #expect(list(projects) == ["app beta zoo"])
    #expect(list(projects) { $0.order = .lastActive } == ["beta app zoo"])
    #expect(list(projects) { $0.order = .attention } == ["zoo beta app"])
  }

  @Test func groupsTheSidebarsProjects() {
    let day = 24.0 * 60
    let projects = [project("app", [("a", 40 * day)]), project("beta", [("b", 0)]), project("zoo", [("z", 0), ("idle", 0)])]
    projects[2].sessions[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)

    #expect(list(projects) { $0.grouping = .status } == ["Waiting: zoo", "Idle: app beta"])
    #expect(list(projects) { $0.grouping = .date } == ["Today: beta zoo", "Older: app"])
  }

  @Test func keepsTheOrderAcrossGroups() {
    let projects = [project("app", [("a", 40 * 24 * 60)]), project("beta", [("b", 0)])]
    var style = ProjectsListStyle()
    style.grouping = .date
    let listed = projectsList(projectsLayout(projects) { _ in true }.projects, style: style, now: now)

    #expect(listed.groups.flatMap(\.projects).map(\.project.name) == ["beta", "app"])
    #expect(listed.projects.map(\.project.name) == ["app", "beta"])
  }

  @Test func aProjectWithNoConversationsPassesTheDateFilter() {
    let made = Project(path: FolderlessProjects(recordsDirectory: AppPaths.support).directory.appending(path: "Trip"))
    var style = ProjectsListStyle()
    style.recency = .today

    #expect(projectsList(projectsLayout([project("old", [("a", 5 * 24 * 60)]), made]) { _ in true }.projects, style: style, now: now).projects.map(\.project.name) == ["Trip"])
  }

  @Test func filtersTheSidebarsProjectsByDate() {
    let day = 24.0 * 60
    let projects = [project("today", [("a", 0), ("old", 90 * day)]), project("week", [("b", 5 * day)]), project("month", [("c", 20 * day)]), project("older", [("d", 60 * day)])]

    #expect(list(projects) == ["month older today week"])
    #expect(list(projects) { $0.recency = .today } == ["today"])
    #expect(list(projects) { $0.recency = .week } == ["today week"])
    #expect(list(projects) { $0.recency = .month } == ["month today week"])
  }

  @Test func talliesWaitingWorkingAndUnread() {
    let app = project("app", [("a", 1), ("b", 2), ("c", 3), ("d", 4), ("e", 5)])
    app.sessions[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    app.sessions[1].owner = SessionOwner(pid: 2, status: "busy", entrypoint: nil)
    app.sessions[2].owner = SessionOwner(pid: 3, status: "busy", entrypoint: nil)
    app.sessions[3].turnEndedAt = now
    let tally = ConversationTally(app.sessions)
    let counts: [Int] = [tally.waiting, tally.working, tally.unread]

    #expect(counts == [1, 2, 1])
  }

  @Test func aStyleSavedWithoutANewerFieldKeepsTheRest() throws {
    let style = try JSONDecoder().decode(ProjectsStyle.self, from: Data(#"{"grouping": 2, "order": 3, "isReversed": true}"#.utf8))

    #expect(style.grouping == .date)
    #expect(style.order == .title)
    #expect(style.isReversed)
    #expect(style.showsPreview)
    #expect(style.filters.isEmpty)
    #expect(style.sidebar == ProjectsListStyle())
  }
}
