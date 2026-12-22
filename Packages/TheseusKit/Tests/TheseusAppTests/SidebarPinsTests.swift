import AppKit
import Foundation
import Testing
@testable import TheseusApp
import TheseusCore

@MainActor
struct SidebarPinsTests {
  struct ServerRow: SidebarRow {
    let name: String
    var linkKind: ItemLink.Kind? { .server }
    var linkKey: String { name }
    var linkTitle: String { name }
  }

  /// A list whose rows belong to `project`, such as the Run list of a worktree conversation in its main project's window.
  final class ServerList: SidebarListController<ServerRow> {
    let project: URL
    let rows: [ServerRow]

    init(project: URL, rows: [ServerRow], links: SidebarLinks) {
      self.project = project
      self.rows = rows
      super.init(label: "Run", empty: "", opensOn: .selection, links: links, id: \.name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ServerList is built in code") }

    override var linkProject: URL? { project }
    override func sections() -> [Section] { [Section(rows: rows)] }
  }

  let folder = FileManager.default.temporaryDirectory.appending(path: "SidebarPinsTests-\(UUID().uuidString)")

  @Test func aListReadsThePinsOfItsOwnLinkProject() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let windowProject = URL(filePath: "/tmp/App")
    let worktree = URL(filePath: "/tmp/App/.claude/worktrees/feature")
    let states = ProjectStates(directory: folder)
    let list = ServerList(project: worktree, rows: [ServerRow(name: "web"), ServerRow(name: "dev")], links: (projects: states, bookmarks: BookmarkStore(directory: folder)))
    let link = try #require(ServerRow(name: "dev").link(in: worktree))

    try states.togglePin([link])

    let sections = list.pinning(list.sections())
    #expect(sections.map { $0.rows.map(\.name) } == [["dev"], ["web"]])
    #expect(states.state(of: windowProject).pins.isEmpty)
    withExtendedLifetime(states) {}
  }
}
