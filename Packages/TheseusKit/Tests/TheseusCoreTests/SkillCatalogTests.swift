import ClaudeEngine
import Foundation
import Testing
import TheseusCore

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
    let skills = SkillCatalog.skills(from: snapshot, project: try temp(), config: try temp())

    for (source, group) in sources { #expect(skills.first { $0.name == "s-\(source)" }?.group == group) }
    #expect(skills.map(\.group) == [.project, .personal, .plugins, .synced, .builtIn, .source("managed")])
  }

  @Test func resolvesUserOnlySkillsFromDisk() throws {
    let config = try temp()
    let project = try temp()
    let folder = config.appending(path: "skills/grill-me")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "---\nname: grill-me\ndescription: Interview me.\ndisable-model-invocation: true\narguments: [topic]\n---\n".write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    let snapshot = SkillSnapshot(loadable: [], commands: [.init(name: "grill-me", description: "Interview me. (user)"), .init(name: "lost", description: "Gone. (project)")])
    let skills = SkillCatalog.skills(from: snapshot, project: project, config: config)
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
    let skill = try #require(SkillCatalog.skills(from: snapshot, project: project, config: try temp()).first)

    #expect(skill.group == .project)
    #expect(skill.file?.lastPathComponent == "component.md")
  }

  @Test func commandsJoinRunnableSkillsAndListedBuiltIns() throws {
    let snapshot = SkillSnapshot(
      loadable: [try loadable("code-review", "built-in"), try loadable("helper", "projectSettings")],
      commands: [.init(name: "goal", description: "Set a goal\nmore", argumentHint: "[condition]", builtin: true), .init(name: "config", description: "Settings", builtin: true), .init(name: "code-review", description: "Review", builtin: true), .init(name: "remind", description: "Remind me. (project)")]
    )
    let commands = SkillCatalog.commands(from: snapshot, project: try temp(), config: try temp())
    let goal = try #require(commands.first { $0.name == "goal" })

    #expect(Set(commands.map(\.name)) == ["code-review", "goal", "remind"])
    #expect(goal.group == .builtIn && goal.userInvocable && !goal.modelInvocable)
    #expect(goal.description == "Set a goal")
    #expect(goal.arguments == ["condition"])
  }

  @Test func commandsLeaveOutUnlistedBuiltInAndSyncedNames() throws {
    let snapshot = SkillSnapshot(
      loadable: [try loadable("dataviz", "built-in"), try loadable("pdf", "syncedSkills"), try loadable("docs", "projectSettings")],
      commands: [.init(name: "dataviz", description: "Charts", builtin: true), .init(name: "pdf", description: "PDFs"), .init(name: "docs", description: "Ours"), .init(name: "reload-skills", description: "Reload", builtin: true)]
    )
    let commands = SkillCatalog.commands(from: snapshot, project: try temp(), config: try temp())
    let skills = SkillCatalog.skills(from: snapshot, project: try temp(), config: try temp())

    #expect(commands.map(\.name) == ["docs"])
    #expect(Set(skills.map(\.name)) == ["dataviz", "pdf", "docs", "reload-skills"])
  }

  @Test func listsBuiltInCommandsTheSlashMenuLists() throws {
    let snapshot = SkillSnapshot(loadable: [try loadable("code-review", "built-in")], commands: [.init(name: "clear", description: "Clear", builtin: true), .init(name: "code-review", description: "Review", argumentHint: "[low]", builtin: true), .init(name: "init", description: "Init", builtin: true)])
    let skills = SkillCatalog.skills(from: snapshot, project: try temp(), config: try temp())

    #expect(skills.map(\.name) == ["code-review", "init"])
    #expect(skills[1].group == .builtIn && skills[1].file == nil && !skills[1].modelInvocable)
    #expect(skills[0].description == "Review")
    #expect(skills[0].userInvocable && skills[0].modelInvocable && skills[0].takesArguments)
  }

  @Test func titlesDropThePluginPrefix() throws {
    let snapshot = SkillSnapshot(loadable: [try loadable("typesafe:typesafe-ai", "plugin")], commands: [])
    let skill = try #require(SkillCatalog.skills(from: snapshot, project: try temp(), config: try temp()).first)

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
