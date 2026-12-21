import Foundation
import Testing
import TheseusCore

/// Hooks in a user file, a managed file and one project's shared and local files, in a temporary folder.
struct ClaudeHooksTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "claude-hooks-\(UUID().uuidString)").resolvingSymlinksInPath()
  var app: URL { base.appending(path: "App") }

  var files: [ClaudeConfig.SettingsFile] { ClaudeConfig.settingsFiles(config: base.appending(path: "config"), managed: base.appending(path: "managed"), projects: [app]) }

  func write(_ text: String, _ path: String) throws {
    let url = base.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  @Test func listsSettingsFilesForEveryScope() {
    #expect(files.map(\.scope) == [.user, .managed, .project, .local])
    #expect(files.map(\.project) == [nil, nil, app, app])
    #expect(files[3].url == app.appending(path: ".claude/settings.local.json"))
  }

  @Test func readsEveryHandlerOfEveryFile() throws {
    defer { cleanUp() }
    try write(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say", "args": ["done"]}]}], "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "true"}, {"type": "prompt", "prompt": "Is it safe?"}]}]}}"#, "config/settings.json")
    try write(#"{"hooks": {"PostToolUse": [{"matcher": "Edit|Write", "hooks": [{"type": "http", "url": "https://hooks.example.com", "headers": {"Authorization": "Bearer secret"}}]}]}}"#, "App/.claude/settings.json")
    try write(#"{"hooks": {"SessionStart": [{"hooks": [{"type": "mcp_tool", "server": "memory", "tool": "load"}]}]}, "model": "opus"}"#, "App/.claude/settings.local.json")

    let hooks = ClaudeConfig.hooks(in: files)
    #expect(hooks.map(\.event) == ["PreToolUse", "PreToolUse", "Stop", "PostToolUse", "SessionStart"])
    #expect(hooks.map(\.matcher) == ["Bash", "Bash", "", "Edit|Write", ""])
    #expect(hooks.map(\.command) == ["true", "Is it safe?", "say done", "https://hooks.example.com", "memory/load"])
    #expect(hooks.map(\.scope) == [.user, .user, .user, .project, .local])
    #expect(hooks.map(\.project) == [nil, nil, nil, app, app])
    #expect(Set(hooks.map(\.id)).count == 5)
    #expect(hooks[3].definition.contains(ClaudeConfig.hidden))
    #expect(!hooks[3].definition.contains("secret"))
    #expect(hooks[0].definition.contains(#""matcher" : "Bash""#))
  }

  @Test func readsNothingFromMissingOrBrokenFiles() throws {
    defer { cleanUp() }
    try write("{ not json", "config/settings.json")
    try write(#"{"hooks": {"Stop": "nonsense"}}"#, "App/.claude/settings.json")

    #expect(ClaudeConfig.hooks(in: files).isEmpty)
  }
}
