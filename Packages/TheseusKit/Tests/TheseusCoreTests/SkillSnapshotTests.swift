import ClaudeEngine
import Foundation
import Testing
import TheseusCore

@Suite struct SkillSnapshotTests {
  @Test func snapshotRoundTrips() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let project = URL(filePath: "/tmp/some project")
    let loadable = try JSONDecoder().decode(ContextUsage.Skill.self, from: Data(#"{"name": "a", "source": "plugin", "tokens": 10, "path": "/x/SKILL.md"}"#.utf8))
    let snapshot = SkillSnapshot(loadable: [loadable], commands: [.init(name: "a", description: "d", aliases: ["b"])])
    snapshot.save(for: project, in: folder)

    #expect(SkillSnapshot.load(for: project, in: folder) == snapshot)
  }

  @Test func projectsDifferingOnlyInPunctuationKeepSeparateSnapshots() {
    #expect(SkillSnapshot.file(for: URL(filePath: "/tmp/my-app")) != SkillSnapshot.file(for: URL(filePath: "/tmp/my_app")))
  }
}
