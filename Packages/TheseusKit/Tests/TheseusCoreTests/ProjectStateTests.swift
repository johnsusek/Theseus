import Foundation
import Synchronization
import Testing
@testable import TheseusCore

@MainActor
struct ProjectStateTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "ProjectStateTests-\(UUID().uuidString)").resolvingSymlinksInPath()
  let project = URL(filePath: "/tmp/Pantry")
  var file: URL { folder.appending(path: "project-state.json") }
  /// A project folder that exists, for pins of files in it.
  var files: URL { folder.appending(path: "files") }

  func makeFile(_ name: String) throws -> URL {
    let url = files.appending(path: name)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    try Data().write(to: url)
    return url
  }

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
    let link = ItemLink(.server, project: project, key: "dev", title: "dev")
    #expect(states.readError != nil)
    state.transcriptLevel = .everything
    state.setPinnedTabs([ItemLink(.tab, project: project, key: "https://example.com", title: "")])
    #expect(throws: (any Error).self) { try states.togglePin([link]) }
    #expect(state.transcriptLevel == .everything)
    #expect(state.pinnedTabs.isEmpty)
    #expect(!states.isPinned(link))
    await states.flush()
    #expect(try Data(contentsOf: file) == damaged)
  }

  @Test func pinsToggleInOrderPerProject() throws {
    defer { cleanUp() }

    let states = ProjectStates(directory: folder)
    let other = URL(filePath: "/tmp/Other")
    let first = ItemLink(.server, project: project, key: "dev", title: "dev")
    let second = ItemLink(.task, project: project, key: "test", title: "test")
    let elsewhere = ItemLink(.server, project: other, key: "dev", title: "dev")

    try states.togglePin([second])
    try states.togglePin([first])
    try states.togglePin([elsewhere])
    #expect(states.state(of: project).pins.map(\.id) == [second.id, first.id])
    #expect(states.state(of: other).pins.map(\.id) == [elsewhere.id])

    // A mixed selection pins the rest; an all-pinned one unpins.
    try states.togglePin([first])
    try states.togglePin([first, second])
    #expect(states.state(of: project).pins.map(\.id) == [second.id, first.id])
    try states.togglePin([first, second])
    #expect(states.state(of: project).pins.isEmpty)
    #expect(states.isPinned(elsewhere))
    #expect(ProjectStates(directory: folder).isPinned(elsewhere))
  }

  @Test func pinnedTabsSaveAfterTheOtherPinsAndKeepTheirOrder() async throws {
    defer { cleanUp() }

    let note = try makeFile("note.md")
    let page = ItemLink(.tab, project: files, key: "http://localhost:5173/", title: "App")
    // A pinned tab's file is never located, so its link stays as made even when nothing is at its path.
    let gone = ItemLink(.tab, project: files, key: files.appending(path: "gone.md").path, title: "")
    let states = ProjectStates(directory: folder)
    let state = states.state(of: files)

    state.setPinnedTabs([page, gone])
    try states.togglePin([.file(note, project: files)])
    #expect(state.pins.map(\.key) == [note.path])
    #expect(state.pinnedTabs == [page, gone])

    try states.togglePin([.file(note, project: files)])
    #expect(state.pins.isEmpty)
    #expect(state.pinnedTabs == [page, gone])

    try states.togglePin([ItemLink(.task, project: files, key: "build", title: "build")])
    state.setPinnedTabs([gone, page])
    await states.flush()

    let saved = try JSONDecoder().decode([String: ProjectState.Saved].self, from: Data(contentsOf: file))
    #expect(saved[files.path]?.pins?.map(\.kind) == [.task, .tab, .tab])
    #expect(saved[files.path]?.pins?.dropFirst().map(\.key) == [gone.key, page.key])

    let restored = ProjectStates(directory: folder).state(of: files)
    #expect(restored.pins.map(\.key) == ["build"])
    #expect(restored.pinnedTabs == [gone, page])
  }

  @Test func aPinnedTabsChangeDoesNotTouchThePins() throws {
    defer { cleanUp() }

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    let pinsChanged = Mutex(false)

    withObservationTracking { _ = state.pins } onChange: { pinsChanged.withLock { $0 = true } }
    state.setPinnedTabs([ItemLink(.tab, project: project, key: "https://example.com/", title: "")])
    #expect(!pinsChanged.withLock { $0 })
    #expect(state.pinnedTabs.count == 1)
  }

  @Test func pinsFollowARenamedFile() async throws {
    defer { cleanUp() }

    let file = try makeFile("old.md")
    let renamed = files.appending(path: "new.md")
    let states = ProjectStates(directory: folder)
    try states.togglePin([.file(file, project: files), ItemLink(.task, project: files, key: "build", title: "build")])
    try FileManager.default.moveItem(at: file, to: renamed)

    #expect(states.state(of: files).pins.map(\.key) == [renamed.path, "build"])
    await states.flush()
    let saved = try JSONDecoder().decode([String: ProjectState.Saved].self, from: Data(contentsOf: self.file))
    #expect(saved[files.path]?.pins?.map(\.key) == [renamed.path, "build"])
  }

  @Test func pinsLeaveOutTrashedAndDeletedFilesUntilTheyReturn() async throws {
    defer { cleanUp() }

    let trashed = try makeFile("trashed.md")
    let deleted = try makeFile("deleted.md")
    let states = ProjectStates(directory: folder)
    try states.togglePin([.file(trashed, project: files), .file(deleted, project: files)])

    try FileManager.default.createDirectory(at: folder.appending(path: ".Trash"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: trashed, to: folder.appending(path: ".Trash/trashed.md"))
    try FileManager.default.removeItem(at: deleted)
    #expect(states.state(of: files).pins.isEmpty)

    try Data("back".utf8).write(to: deleted)
    #expect(states.state(of: files).pins.map(\.key) == [deleted.path])
    #expect(ItemLink.isTrashed(folder.appending(path: ".Trash/trashed.md").path))
    await states.flush()
  }
}
