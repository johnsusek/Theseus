import Foundation
import Testing
import TheseusCore

/// Permission rules in a user file, a managed file and two projects' shared and local files, in a temporary folder.
struct ClaudePermissionsTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "claude-permissions-\(UUID().uuidString)").resolvingSymlinksInPath()
  var app: URL { base.appending(path: "App") }
  var site: URL { base.appending(path: "Site") }

  var files: [ClaudeConfig.SettingsFile] { ClaudeConfig.settingsFiles(config: base.appending(path: "config"), managed: base.appending(path: "managed"), projects: [app, site]) }

  func write(_ text: String, _ path: String) throws {
    let url = base.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  @Test func listsUserRulesOnceAndProjectRulesPerProject() throws {
    defer { cleanUp() }
    try write(#"{"permissions": {"allow": ["Bash(swift test:*)", "WebFetch"], "ask": ["Bash(git push:*)"]}}"#, "config/settings.json")
    try write(#"{"permissions": {"deny": ["Bash(git push:*)"], "allow": ["Edit(Tests/**)"]}}"#, "App/.claude/settings.json")
    try write(#"{"permissions": {"ask": ["Edit(Tests/**)"]}}"#, "App/.claude/settings.local.json")

    let rules = ClaudeConfig.permissions(in: files)
    #expect(rules.map(\.rule) == ["Bash(git push:*)", "Bash(swift test:*)", "WebFetch", "Bash(git push:*)", "Edit(Tests/**)"])
    #expect(rules.map(\.project) == [nil, nil, nil, app, app])

    let push = rules[3]
    #expect(push.levels == [.user: .ask, .project: .deny])
    #expect(push.resolved == .deny)
    #expect(push.sources == [.project])
    #expect(push.files[.user] == base.appending(path: "config/settings.json"))
    #expect(push.files[.project] == app.appending(path: ".claude/settings.json"))

    let edit = rules[4]
    #expect(edit.levels == [.project: .allow, .local: .ask])
    #expect(edit.resolved == .ask)
    #expect(edit.sources == [.local])
    #expect(edit.files[.user] == nil)
  }

  @Test func theStrongestBehaviorWinsWhicheverFileSetsIt() throws {
    defer { cleanUp() }
    try write(#"{"permissions": {"deny": ["Read(~/.ssh/**)"]}}"#, "config/settings.json")
    try write(#"{"permissions": {"allow": ["Read(~/.ssh/**)"]}}"#, "Site/.claude/settings.local.json")
    try write(#"{"permissions": {"allow": ["Bash(ls)"], "deny": ["Bash(ls)"]}}"#, "managed/managed-settings.json")

    let rules = ClaudeConfig.permissions(in: files)
    let ssh = try #require(rules.first { $0.project == site })
    #expect(ssh.resolved == .deny)
    #expect(ssh.sources == [.user])
    #expect(rules.first { $0.rule == "Bash(ls)" }?.levels == [.managed: .deny])
  }

  @Test func managedOnlyRulesLeaveTheOthersWithoutEffect() throws {
    defer { cleanUp() }
    try write(#"{"allowManagedPermissionRulesOnly": true, "permissions": {"ask": ["Bash(rm:*)"]}}"#, "managed/managed-settings.json")
    try write(#"{"permissions": {"allow": ["Bash(rm:*)", "Bash(ls)"]}}"#, "App/.claude/settings.json")

    let rules = ClaudeConfig.permissions(in: files).filter { $0.project == app }
    #expect(rules.map(\.rule) == ["Bash(ls)", "Bash(rm:*)"])
    #expect(rules.map(\.resolved) == [nil, .ask])
  }

  @Test func readsManagedDropInsInAlphabeticalOrder() throws {
    defer { cleanUp() }
    try write(#"{"allowManagedPermissionRulesOnly": true, "permissions": {"allow": ["Bash(ls)"]}}"#, "managed/managed-settings.json")
    try write(#"{"permissions": {"deny": ["Bash(ls)"]}}"#, "managed/managed-settings.d/20-security.json")
    try write(#"{"allowManagedPermissionRulesOnly": false}"#, "managed/managed-settings.d/10-base.json")
    try write(#"{"permissions": {"deny": ["WebFetch"]}}"#, "managed/managed-settings.d/.hidden.json")
    try write(#"{"permissions": {"deny": ["WebFetch"]}}"#, "managed/managed-settings.d/notes.txt")
    try write(#"{"permissions": {"allow": ["WebFetch"]}}"#, "App/.claude/settings.json")

    #expect(files.filter { $0.scope == .managed }.map(\.url.lastPathComponent) == ["managed-settings.json", "10-base.json", "20-security.json"])

    let rules = ClaudeConfig.permissions(in: files)
    let list = try #require(rules.first { $0.rule == "Bash(ls)" })
    #expect(list.levels == [.managed: .deny])
    #expect(list.files[.managed] == base.appending(path: "managed/managed-settings.d/20-security.json"))
    #expect(rules.first { $0.rule == "WebFetch" }?.resolved == .allow)
  }
}
