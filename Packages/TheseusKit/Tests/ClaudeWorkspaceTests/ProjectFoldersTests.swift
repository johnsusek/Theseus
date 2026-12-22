import Foundation
import Testing
@testable import ClaudeWorkspace

struct ProjectFoldersTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "folders-\(UUID().uuidString)", directoryHint: .isDirectory)
  var project: URL { root.appending(path: "App", directoryHint: .isDirectory) }

  @Test func addsAndRemovesInTheLocalSettings() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let notes = root.appending(path: "Notes", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: project.appending(path: ".claude"), withIntermediateDirectories: true)
    try Data(#"{"permissions": {"allow": ["Bash(ls:*)"]}}"#.utf8).write(to: ProjectFolders.settings(of: project))

    #expect(ProjectFolders.folders(of: project).isEmpty)

    try await ProjectFolders.add(notes, to: project)
    try await ProjectFolders.add(notes, to: project)
    let settings = try ClaudeJSONFile.read(ProjectFolders.settings(of: project))
    #expect((settings["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(ls:*)"])
    #expect(ProjectFolders.folders(of: project).map(\.path) == [notes.standardizedFileURL.path])
    // The folder is missing, so no launch names it.
    #expect(ProjectFolders.launchArguments(for: project).isEmpty)

    try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
    #expect(ProjectFolders.launchArguments(for: project) == ["--add-dir", notes.standardizedFileURL.path])

    try await ProjectFolders.remove(notes, from: project)
    #expect(ProjectFolders.folders(of: project).isEmpty)
  }

  @Test func readsRelativeAndHomePathsAndRemovesThemAsWritten() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: project.appending(path: ".claude"), withIntermediateDirectories: true)
    try Data(#"{"permissions": {"additionalDirectories": ["../Notes/", "~/Shared"]}}"#.utf8).write(to: ProjectFolders.settings(of: project))

    let folders = ProjectFolders.folders(of: project)
    #expect(folders.map(\.path) == [root.appending(path: "Notes").standardizedFileURL.path, URL.homeDirectory.appending(path: "Shared").path])

    try await ProjectFolders.remove(folders[0], from: project)
    #expect(ProjectFolders.folders(of: project).map(\.path) == [URL.homeDirectory.appending(path: "Shared").path])
  }
}
