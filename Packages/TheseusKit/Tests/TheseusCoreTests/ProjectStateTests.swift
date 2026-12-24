import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct ProjectStateTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "ProjectStateTests-\(UUID().uuidString)").resolvingSymlinksInPath()
  let project = URL(filePath: "/tmp/Pantry")
  var file: URL { folder.appending(path: "project-state.json") }

  func cleanUp() {
    #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func eachProjectHasOneStateThatSurvivesALaunch() async throws {
    defer { cleanUp() }

    let opened = Date(timeIntervalSince1970: 1_800_000_000)
    let tab = ItemLink(.tab, project: project, key: "https://example.com/", title: "Docs")
    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    #expect(states.state(of: URL(filePath: "/tmp/./Pantry/")) === state)

    state.changedFilesOnly = true
    state.transcriptLevel = .verbose
    state.expandedFolders = ["/tmp/Pantry/Sources", "/tmp/Pantry/Docs"]
    state.openedAt = opened
    state.setPinnedTabs([tab])
    states.state(of: URL(filePath: "/tmp/Other")).openedAt = opened
    await states.flush()

    let reloaded = ProjectStates(directory: folder)
    let restored = reloaded.state(of: project)
    #expect(restored.changedFilesOnly)
    #expect(restored.transcriptLevel == .verbose)
    #expect(restored.expandedFolders == ["/tmp/Pantry/Sources", "/tmp/Pantry/Docs"])
    #expect(restored.pinnedTabs == [tab])
    #expect(reloaded.openedDates == ["/tmp/Pantry": opened, "/tmp/Other": opened])
  }

  @Test func aTurnsChangesSaveOnceAtItsEnd() async throws {
    defer { cleanUp() }

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)

    for name in ["A", "B", "C"] { state.expandedFolders.insert("/tmp/Pantry/\(name)") }

    #expect(!FileManager.default.fileExists(atPath: file.path))
    await states.flush()
    #expect(ProjectStates(directory: folder).state(of: project).expandedFolders == ["/tmp/Pantry/A", "/tmp/Pantry/B", "/tmp/Pantry/C"])
  }

  @Test func defaultsAreLeftOutOfTheFile() async throws {
    defer { cleanUp() }

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    state.changedFilesOnly = true
    await states.flush()
    #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: Data(contentsOf: file)) == ["/tmp/Pantry": ["changedFilesOnly": true]])

    state.changedFilesOnly = false
    await states.flush()
    #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: Data(contentsOf: file)).isEmpty)
  }

  @Test func anUnreadableFileIsNotSavedOver() async throws {
    defer { cleanUp() }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let damaged = Data("{".utf8)
    try damaged.write(to: file)

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    #expect(states.readError != nil)
    state.transcriptLevel = .everything
    state.setPinnedTabs([ItemLink(.tab, project: project, key: "https://example.com", title: "")])
    #expect(state.transcriptLevel == .everything)
    #expect(state.pinnedTabs.isEmpty)
    await states.flush()
    #expect(try Data(contentsOf: file) == damaged)
  }

  @Test func pinnedTabsKeepTheirOrder() async throws {
    defer { cleanUp() }

    let page = ItemLink(.tab, project: project, key: "http://localhost:5173/", title: "App")
    // A pinned tab's file is never located, so its link stays as made even when nothing is at its path.
    let gone = ItemLink(.tab, project: project, key: folder.appending(path: "gone.md").path, title: "")
    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)

    state.setPinnedTabs([page, gone])
    state.setPinnedTabs([gone, page])
    await states.flush()

    let saved = try JSONDecoder().decode([String: ProjectState.Saved].self, from: Data(contentsOf: file))
    #expect(saved[project.path]?.pinnedTabs?.map(\.key) == [gone.key, page.key])
    #expect(ProjectStates(directory: folder).state(of: project).pinnedTabs == [gone, page])
  }
}
