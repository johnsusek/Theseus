import Foundation
import Testing
import TheseusCore

@MainActor
struct ProjectStateTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "ProjectStateTests-\(UUID().uuidString)")
  let project = URL(filePath: "/tmp/Pantry")
  var file: URL { folder.appending(path: "project-state.json") }

  @Test func eachProjectHasOneStateThatSurvivesALaunch() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let opened = Date(timeIntervalSince1970: 1_800_000_000)
    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    #expect(states.state(of: URL(filePath: "/tmp/./Pantry/")) === state)

    state.changedFilesOnly = true
    state.transcriptLevel = .verbose
    state.expandedFolders = ["/tmp/Pantry/Sources", "/tmp/Pantry/Docs"]
    state.openedAt = opened
    states.state(of: URL(filePath: "/tmp/Other")).openedAt = opened

    withExtendedLifetime(states) {}
    let reloaded = ProjectStates(directory: folder)
    let restored = reloaded.state(of: project)
    #expect(restored.changedFilesOnly)
    #expect(restored.transcriptLevel == .verbose)
    #expect(restored.expandedFolders == ["/tmp/Pantry/Sources", "/tmp/Pantry/Docs"])
    #expect(reloaded.openedDates == ["/tmp/Pantry": opened, "/tmp/Other": opened])
  }

  @Test func defaultsAreLeftOutOfTheFile() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    state.changedFilesOnly = true
    #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: Data(contentsOf: file)) == ["/tmp/Pantry": ["changedFilesOnly": true]])

    state.changedFilesOnly = false
    #expect(try JSONDecoder().decode([String: [String: Bool]].self, from: Data(contentsOf: file)).isEmpty)
    withExtendedLifetime(states) {}
  }

  @Test func anUnreadableFileIsNotSavedOver() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let damaged = Data("{".utf8)
    try damaged.write(to: file)

    let states = ProjectStates(directory: folder)
    let state = states.state(of: project)
    state.transcriptLevel = .everything
    #expect(state.transcriptLevel == .everything)
    #expect(try Data(contentsOf: file) == damaged)
    withExtendedLifetime(states) {}
  }
}
