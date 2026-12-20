import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@Suite struct FrontmatterTests {
  @Test func readsQuotedValuesAndNestedPairs() {
    let fields = frontmatter(of: "---\nname: \"a \\\"b\\\"\"\nother: 'it''s'\nmetadata:\n  type: user\n---\nbody")

    #expect(fields["name"] == "a \"b\"")
    #expect(fields["other"] == "it's")
    #expect(fields["metadata.type"] == "user")
  }

  @Test func readsBlockScalars() {
    let fields = frontmatter(of: "---\nfolded: >\n  one\n  two\n\n  three\nliteral: |\n  first\n  second\nafter: x\n---")

    #expect(fields["folded"] == "one two\nthree")
    #expect(fields["literal"] == "first\nsecond")
    #expect(fields["after"] == "x")
  }

  @Test func readsBothListForms() {
    let fields = frontmatter(of: "---\ninline: [a, \"b\"]\ndashes:\n  - one\n  - 'two'\ntop:\n- three\nafter: y\n---")

    #expect(fields["inline"] == "a, b")
    #expect(fields["dashes"] == "one, two")
    #expect(fields["top"] == "three")
    #expect(fields["after"] == "y")
  }
}

@Suite struct SkillCatalogTests {
  func loadable(_ name: String, _ source: String, path: String? = nil) throws -> ContextUsage.Skill {
    var entry: [String: Any] = ["name": name, "source": source, "tokens": 10]
    if let path { entry["path"] = path }
    return try JSONDecoder().decode(ContextUsage.Skill.self, from: JSONSerialization.data(withJSONObject: entry))
  }

  func temp() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @Test func mapsEachSourceToItsGroup() throws {
    let sources = ["projectSettings": Skill.Group.project, "userSettings": .personal, "plugin": .plugins, "syncedSkills": .synced, "built-in": .builtIn, "managed": .source("managed")]
    let snapshot = SkillSnapshot(loadable: try sources.keys.map { try loadable("s-\($0)", $0) }, commands: [])
    let skills = SkillCatalog.skills(from: snapshot, project: try temp(), home: try temp())

    for (source, group) in sources { #expect(skills.first { $0.name == "s-\(source)" }?.group == group) }
    #expect(skills.map(\.group) == [.project, .personal, .plugins, .synced, .builtIn, .source("managed")])
  }

  @Test func resolvesUserOnlySkillsFromDisk() throws {
    let home = try temp()
    let project = try temp()
    let folder = home.appending(path: ".claude/skills/grill-me")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "---\nname: grill-me\ndescription: Interview me.\ndisable-model-invocation: true\narguments: [topic]\n---\n".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    let snapshot = SkillSnapshot(loadable: [], commands: [.init(name: "grill-me", description: "Interview me. (user)"), .init(name: "lost", description: "Gone. (project)")])
    let skills = SkillCatalog.skills(from: snapshot, project: project, home: home)
    let grill = try #require(skills.first { $0.name == "grill-me" })
    let lost = try #require(skills.first { $0.name == "lost" })

    #expect(grill.group == .personal)
    #expect(grill.description == "Interview me.")
    #expect(grill.userInvocable && !grill.modelInvocable && grill.takesArguments)
    #expect(lost.group == .other)
    #expect(lost.file == nil)
    #expect(lost.description == "Gone.")
  }

  @Test func resolvesNestedCommandsFromTheirSubfolder() throws {
    let project = try temp()
    let folder = project.appending(path: ".claude/commands/frontend")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "---\ndescription: Make a component.\n---\n".write(to: folder.appending(path: "component.md"), atomically: true, encoding: .utf8)
    let snapshot = SkillSnapshot(loadable: [], commands: [.init(name: "frontend:component", description: "Make a component. (project)")])
    let skill = try #require(SkillCatalog.skills(from: snapshot, project: project, home: try temp()).first)

    #expect(skill.group == .project)
    #expect(skill.file?.lastPathComponent == "component.md")
  }

  @Test func leavesOutBuiltInCommandsClaudeCannotLoad() throws {
    let snapshot = SkillSnapshot(loadable: [try loadable("code-review", "built-in")], commands: [.init(name: "clear", description: "Clear", builtin: true), .init(name: "code-review", description: "Review", argumentHint: "[low]", builtin: true)])
    let skills = SkillCatalog.skills(from: snapshot, project: try temp(), home: try temp())

    #expect(skills.map(\.name) == ["code-review"])
    #expect(skills[0].description == "Review")
    #expect(skills[0].userInvocable && skills[0].modelInvocable && skills[0].takesArguments)
  }

  @Test func titlesDropThePluginPrefix() throws {
    let snapshot = SkillSnapshot(loadable: [try loadable("typesafe:typesafe-ai", "plugin")], commands: [])
    let skill = try #require(SkillCatalog.skills(from: snapshot, project: try temp(), home: try temp()).first)

    #expect(skill.title == "typesafe-ai")
    #expect(!skill.userInvocable)
  }

  @Test func snapshotRoundTrips() throws {
    let folder = try temp()
    let project = URL(filePath: "/tmp/some project")
    let snapshot = SkillSnapshot(loadable: [try loadable("a", "plugin", path: "/x/SKILL.md")], commands: [.init(name: "a", description: "d", aliases: ["b"])])
    snapshot.save(for: project, in: folder)

    #expect(SkillSnapshot.load(for: project, in: folder) == snapshot)
  }

  @Test func projectsDifferingOnlyInPunctuationKeepSeparateSnapshots() {
    #expect(SkillSnapshot.file(for: URL(filePath: "/tmp/my-app")) != SkillSnapshot.file(for: URL(filePath: "/tmp/my_app")))
  }
}
