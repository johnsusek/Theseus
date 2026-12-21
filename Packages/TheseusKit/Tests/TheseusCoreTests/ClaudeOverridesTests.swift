import Foundation
import Testing
@testable import TheseusCore

struct ClaudeOverridesTests {
  let app = URL(filePath: "/Code/App")
  let site = URL(filePath: "/Code/Site")

  func file(_ name: String, _ scope: ClaudeConfig.Scope, _ path: String, project: URL? = nil) -> ClaudeConfig.File {
    ClaudeConfig.File(name: name, scope: scope, project: project, url: URL(filePath: path), summary: "", modified: .distantPast)
  }

  @Test func aStrongerGlobalItemDimsAWeakerOne() {
    let contenders = [ClaudeConfig.Contender(id: "managed", name: "x", project: nil, rank: 0), ClaudeConfig.Contender(id: "user", name: "x", project: nil, rank: 1)]
    #expect(ClaudeConfig.overrides(contenders) == ["user": .everywhere(winner: "managed")])
  }

  @Test func aUserSkillBeatsAProjectOneAndASkillBeatsACommand() {
    let skills = [
      file("ship", .user, "/home/.claude/skills/ship/SKILL.md"),
      file("ship", .project, "/Code/App/.claude/skills/ship/SKILL.md", project: app),
      file("lint", .project, "/Code/App/.claude/commands/lint.md", project: app),
      file("lint", .project, "/Code/App/.claude/skills/lint/SKILL.md", project: app),
      file("lint", .project, "/Code/Site/.claude/commands/lint.md", project: site),
      file("pdf", .claudeAI, "/home/.claude/skills/synced/a/pdf/SKILL.md"),
      file("pdf", .user, "/home/.claude/skills/pdf/SKILL.md")
    ]

    let overrides = ClaudeConfig.overrides(ClaudeConfig.contenders(skills: skills))
    #expect(overrides == [
      "/Code/App/.claude/skills/ship/SKILL.md": .everywhere(winner: "/home/.claude/skills/ship/SKILL.md"),
      "/Code/App/.claude/commands/lint.md": .everywhere(winner: "/Code/App/.claude/skills/lint/SKILL.md")
    ])
  }

  @Test func aUserItemLosingInSomeProjectsNamesThem() {
    let servers = [
      ClaudeConfig.Server(name: "db", scope: .user, project: nil, file: URL(filePath: "/s"), launch: "", definition: ""),
      ClaudeConfig.Server(name: "db", scope: .local, project: site, file: URL(filePath: "/s"), launch: "", definition: ""),
      ClaudeConfig.Server(name: "db", scope: .project, project: app, file: URL(filePath: "/App/.mcp.json"), launch: "", definition: ""),
      ClaudeConfig.Server(name: "db", scope: .local, project: app, file: URL(filePath: "/s"), launch: "", definition: "")
    ]

    let overrides = ClaudeConfig.overrides(ClaudeConfig.contenders(servers: servers))
    #expect(overrides[servers[0].id] == .inProjects([app, site]))
    #expect(overrides[servers[1].id] == nil)
    #expect(overrides[servers[2].id] == .everywhere(winner: servers[3].id))
    #expect(overrides[servers[3].id] == nil)
  }

  @Test func aProjectAgentBeatsAUserOne() {
    let agents = [file("review", .user, "/home/.claude/agents/review.md"), file("review", .project, "/Code/App/.claude/agents/review.md", project: app)]

    let overrides = ClaudeConfig.overrides(ClaudeConfig.contenders(agents: agents))
    #expect(overrides == ["/home/.claude/agents/review.md": .inProjects([app])])
  }

  @Test func aPluginsStrongestFileHoldsItsSwitch() {
    let plugin = { (scope: ClaudeConfig.Scope, project: URL?) in ClaudeConfig.Plugin(name: "lint", marketplace: "market", scope: scope, project: project, version: "", summary: "", file: nil) }
    let plugins = [plugin(.user, nil), plugin(.project, app), plugin(.local, app), plugin(.claudeAI, nil)]

    let overrides = ClaudeConfig.overrides(ClaudeConfig.contenders(plugins: plugins))
    #expect(overrides == [plugins[0].id: .inProjects([app]), plugins[1].id: .everywhere(winner: plugins[2].id)])
  }
}
