import Foundation
import Testing
@testable import TheseusCore

struct DoctorTests {
  @Test func findsTheTrailingCommaOutsideStrings() {
    #expect(DoctorChecks.trailingCommaLine(in: "{\n  \"allow\": [\n    \"Bash(npm run build)\",\n  ]\n}") == 3)
    #expect(DoctorChecks.trailingCommaLine(in: "{\r\n  \"a\": 1,\r\n}") == 2)
    #expect(DoctorChecks.trailingCommaLine(in: "{\"a\": \"x,]\", \"b\": \"\\\",}\"}") == nil)
    #expect(DoctorChecks.trailingCommaLine(in: "{\"a\": [1, 2], \"b\": {}}") == nil)
  }

  @Test func parsesJSONAsTheCLIDoes() throws {
    let folder = try scratchFolder()
    let file = folder.appending(path: "settings.json")
    #expect(isMissing(DoctorChecks.parse(file)))

    try write("{\"a\": 1,}", to: file)
    #expect(reason(DoctorChecks.parse(file)) == .trailingComma(line: 1))

    try write("[1, 2]", to: file)
    #expect(reason(DoctorChecks.parse(file)) == .notObject)

    try write("{\"a\": 1", to: file)

    if case .text(let message) = reason(DoctorChecks.parse(file)) {
      #expect(!message.isEmpty)
    } else {
      Issue.record("A broken file gave no message")
    }

    try write("{\n  // dev servers\n  \"configurations\": [],\n}", to: file)
    #expect(reason(DoctorChecks.parse(file, lenient: true)) == nil)
    #expect(!isMissing(DoctorChecks.parse(file, lenient: true)))
  }

  @Test func readsImportsThatNameFilesOutsideCode() {
    let text = """
      See @docs/rules.md and @~/notes.md (or @./local.md).
      Write `@skip.md` and mail me@site.com, then install @types/node for @name.
      ```
      @fenced.md
      ```
      """
    #expect(DoctorChecks.imports(in: text) == ["docs/rules.md", "~/notes.md", "./local.md"])
  }

  @Test func readsMemoryLinksToFiles() {
    #expect(DoctorChecks.memoryLinks(in: "- [A](a.md) - first\n- [Site](https://x.com)\n- [C](c%20d.md#top)\n- [Top](#top)") == ["a.md", "c d.md"])
  }

  @Test func findsEachProblemOnce() throws {
    let home = try scratchFolder()
    let project = home.appending(path: "Code/app", directoryHint: .isDirectory)
    let bin = home.appending(path: "bin", directoryHint: .isDirectory)
    let config = home.appending(path: ".claude", directoryHint: .isDirectory)
    let now = Date()
    try write("", to: bin.appending(path: "tool"))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "tool").path)

    try write("{\"enabledPlugins\": {\"gone@market\": true, \"here@market\": true, \"off@market\": false}}", to: config.appending(path: "settings.json"))
    try write("{\"version\": 2, \"plugins\": {\"here@market\": [{\"installPath\": \"\(home.path)/plugins/here\"}]}}", to: config.appending(path: "plugins/installed_plugins.json"))
    try write("""
      {"mcpServers": {"good": {"command": "tool"}, "bad": {"command": "nothere", "env": {"KEY": "secret"}}, "web": {"type": "http", "url": "https://x"}},
       "projects": {"\(project.path)": {"mcpServers": {"local": {"command": "/no/such/server"}}}}}
      """, to: home.appending(path: ".claude.json"))
    try write("{\"github\": {\"timestamp\": \(now.timeIntervalSince1970 * 1000)}, \"old\": {\"timestamp\": 0}}", to: config.appending(path: "mcp-needs-auth-cache.json"))

    let oldSkill = config.appending(path: "skills/old/SKILL.md")
    try write("---\nname: old\ndescription: Old\n---\n", to: oldSkill)
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-200 * 86400)], ofItemAtPath: oldSkill.path)
    try FileManager.default.createDirectory(at: config.appending(path: "skills/empty"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: config.appending(path: "skills/dangling"), withDestinationURL: home.appending(path: "nowhere"))
    try write("---\nname: helper\n---\nHelps.", to: config.appending(path: "agents/helper.md"))
    try write("---\nname: open\ndescription: Never closes\n", to: config.appending(path: "commands/open.md"))
    try write("Read @docs/missing.md first.", to: config.appending(path: "CLAUDE.md"))

    try write("{\"a\": 1,}", to: project.appending(path: ".claude/settings.json"))
    try write("{\"disabledMcpjsonServers\": [\"off\"]}", to: project.appending(path: ".claude/settings.local.json"))
    try write("{\"mcpServers\": {\"homebridge\": {\"command\": \"./dist/mcp\"}, \"off\": {\"command\": \"nothere\"}}}", to: project.appending(path: ".mcp.json"))
    try write("---\nname: old\ndescription: Shadowed\n---\n", to: project.appending(path: ".claude/skills/old/SKILL.md"))
    try write("{\n  // dev\n  \"configurations\": [{\"name\": \"dev\", \"runtimeExecutable\": \"nothere\"}, {\"name\": \"ok\", \"runtimeExecutable\": \"tool\"}],\n}", to: project.appending(path: ".claude/launch.json"))
    try write("- [Gone](gone.md)\n", to: ClaudeConfig.memoryFolder(of: project, in: config.appending(path: "projects")).appending(path: "MEMORY.md"))

    // The home folder as a project shares the user's .claude folder, which is checked once.
    let problems = DoctorChecks.all(home: home, config: config, globalConfig: home.appending(path: ".claude.json"), projects: [project, home], claude: .missing(searchPath: bin.path), now: now)
    let found = problems.map { "\($0.kind.rawValue) \($0.project == nil ? "~" : $0.project?.lastPathComponent ?? "") \($0.item)" }

    #expect(found == [
      "claudeMissing ~ claude",
      "serverCommandMissing ~ bad",
      "pluginNotInstalled ~ gone@market",
      "pluginMissing ~ here@market",
      "brokenLink ~ ~/.claude/skills/dangling",
      "skillFileMissing ~ ~/.claude/skills/empty",
      "frontmatterUnclosed ~ ~/.claude/commands/open.md",
      "agentIncomplete ~ ~/.claude/agents/helper.md",
      "settingsUnreadable app .claude/settings.json",
      "serverCommandMissing app homebridge",
      "serverCommandMissing app local",
      "launchCommandMissing app dev",
      "sharedName app old",
      "importMissing ~ ~/.claude/CLAUDE.md",
      "serverNeedsSignIn ~ github",
      "skillUnused ~ old",
      "memoryLinkMissing app gone.md"
    ])
    #expect(problems.first { $0.item == "bad" }?.text?.contains("secret") == false)
    #expect(problems.first { $0.kind == .settingsUnreadable }?.reason == .trailingComma(line: 1))
    #expect(Set(problems.map(\.id)).count == problems.count)
  }

  @Test func findsASecondClaude() throws {
    let home = try scratchFolder()
    let config = home.appending(path: ".claude", directoryHint: .isDirectory)

    for path in ["first/claude", "versions/2.0.0", "other/claude"] {
      try write("", to: home.appending(path: path))
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: path).path)
    }

    for folder in ["linked", "again"] {
      try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: home.appending(path: "\(folder)/claude"), withDestinationURL: home.appending(path: "versions/2.0.0"))
    }

    let check = { (folders: [String]) in
      let searchPath = folders.map { home.appending(path: $0).path }.joined(separator: ":")
      return DoctorChecks.all(home: home, config: config, globalConfig: home.appending(path: ".claude.json"), projects: [], claude: .found(searchPath: searchPath), now: .now)
    }

    // One file by two links, and a folder listed twice, are one install.
    #expect(check(["linked", "again", "linked", "missing"]).isEmpty)

    // A folder named claude is not an install.
    try FileManager.default.createDirectory(at: home.appending(path: "folder/claude"), withIntermediateDirectories: true)
    #expect(check(["folder", "linked"]).isEmpty)

    let problems = check(["first", "linked", "again", "other"])
    #expect(problems.map(\.kind) == [.claudeDuplicate])
    #expect(problems.first?.item == "~/first/claude")
    #expect(problems.first?.text == "~/first/claude\n~/linked/claude -> ~/versions/2.0.0\n~/other/claude")
    #expect(problems.first?.kind.isError == false)
  }

  private func scratchFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "DoctorTests-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
  }

  private func isMissing(_ parsed: DoctorChecks.Parsed) -> Bool {
    guard case .missing = parsed else { return false }

    return true
  }

  private func reason(_ parsed: DoctorChecks.Parsed) -> DoctorProblem.Reason? {
    guard case .failed(let reason, _) = parsed else { return nil }

    return reason
  }
}
