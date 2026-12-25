import ClaudeEngine
import Foundation
import Testing
import TheseusCore

@Suite struct SkillArgumentsTests {
  func temp() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// A project command named `name` whose file holds `frontmatter`, with `hint` as the CLI reports it.
  func command(_ name: String, frontmatter: String, hint: String = "") throws -> Skill {
    let project = try temp()
    let folder = project.appending(path: ".claude/commands")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "---\n\(frontmatter)\n---\nBody\n".write(to: folder.appending(path: "\(name).md"), atomically: true, encoding: .utf8)
    let snapshot = SkillSnapshot(loadable: [], commands: [.init(name: name, description: "A command. (project)", argumentHint: hint)])
    return try #require(SkillCatalog.skills(from: snapshot, project: project, config: try temp()).first)
  }

  func loadable(_ name: String) throws -> ContextUsage.Skill {
    try JSONDecoder().decode(ContextUsage.Skill.self, from: JSONSerialization.data(withJSONObject: ["name": name, "source": "projectSettings", "tokens": 10]))
  }

  @Test func parsesHints() {
    #expect(Skill.argumentNames(hint: "[interval] [prompt]") == ["interval", "prompt"])
    #expect(Skill.argumentNames(hint: "<issue> [branch]") == ["issue", "branch"])
    #expect(Skill.argumentNames(hint: "[issue number]") == ["issue number"])
    #expect(Skill.argumentNames(hint: "file format") == ["file", "format"])
    #expect(Skill.argumentNames(hint: "[files...]") == ["files"])
    #expect(Skill.argumentNames(hint: "paths...") == ["paths"])
    #expect(Skill.argumentNames(hint: "[on|off]") == ["on|off"])
    #expect(Skill.argumentNames(hint: "").isEmpty)
    #expect(Skill.argumentNames(hint: "   ").isEmpty)
  }

  @Test func readsDeclaredArgumentsInEveryForm() throws {
    let inline = try command("inline", frontmatter: "arguments: [issue, branch]")
    let words = try command("words", frontmatter: "arguments: issue branch")
    let block = try command("block", frontmatter: "arguments:\n  - issue\n  - branch")
    let bracketed = try command("bracketed", frontmatter: "arguments: [issue branch]")

    for skill in [inline, words, block, bracketed] {
      #expect(skill.arguments == ["issue", "branch"])
      #expect(skill.namesArguments)
    }
  }

  @Test func declaredArgumentsWinOverTheHint() throws {
    let skill = try command("fix", frontmatter: "arguments: [issue]\nargument-hint: \"[number] [branch]\"")

    #expect(skill.arguments == ["issue"])
    #expect(skill.namesArguments)
  }

  @Test func takesNamesFromTheHint() throws {
    let fromFile = try command("loop", frontmatter: "argument-hint: [interval] [prompt]")
    let fromCLI = try command("echo", frontmatter: "description: Echo", hint: "<text>")
    let phrase = try command("issue", frontmatter: "argument-hint: [issue number]")
    let none = try command("plain", frontmatter: "description: Plain")

    #expect(fromFile.arguments == ["interval", "prompt"] && !fromFile.namesArguments)
    #expect(fromCLI.arguments == ["text"])
    #expect(phrase.arguments == ["issue number"])
    #expect(none.arguments.isEmpty && !none.takesArguments)
  }

  @Test func buildsTheMessage() throws {
    let named = try command("fix", frontmatter: "arguments: [issue, branch, note]")
    let hinted = try command("loop", frontmatter: "argument-hint: [interval] [prompt]")
    let plain = try command("plain", frontmatter: "description: Plain")

    #expect(plain.message([]) == "/plain")
    #expect(named.message(["12", "main", "ok"]) == "/fix 12 main ok")
    #expect(named.message([" 12 ", "", "  "]) == "/fix 12")
    #expect(named.message(["", "main", ""]) == "/fix \"\" main")
    #expect(named.message(["two words", "main"]) == "/fix \"two words\" main")
    #expect(named.message(["say \"hi\" now", "don't"]) == "/fix \"say \\\"hi\\\" now\" \"don't\"")
    #expect(named.message(["a\\b"]) == "/fix \"a\\\\b\"")
    #expect(hinted.message(["5m", "check the build"]) == "/loop 5m check the build")
    #expect(hinted.message(["", "check"]) == "/loop \"\" check")
  }

  @Test func commandLinksAreKeyedByName() throws {
    let skill = try command("fix", frontmatter: "description: Fix")
    let project = URL(filePath: "/tmp/project/")
    let link = ItemLink.command(skill, project: project)

    #expect(link.id == "command|/tmp/project|fix")
    #expect(link.title == "fix")
    #expect(!link.isFileBacked)
    #expect(link.fileBookmark == nil)
  }

  @Test func choosesBookmarkedRunnableCommandsInBookmarkOrder() throws {
    let project = try temp()
    let other = try temp()
    let snapshot = SkillSnapshot(loadable: [try loadable("claude-only")], commands: [.init(name: "alpha", description: "A"), .init(name: "beta", description: "B")])
    let skills = SkillCatalog.skills(from: snapshot, project: project, config: try temp())
    let link = { (name: String, folder: URL) in ItemLink(.command, project: folder, key: name, title: name) }
    let bookmarks = [link("beta", project), link("alpha", other), link("gone", project), link("claude-only", project), ItemLink(.page, project: project, key: "https://example.com", title: "Page"), link("alpha", project)]

    let rows = BookmarkedCommand.rows(bookmarks, skills: skills, project: project)

    #expect(rows.map(\.skill.name) == ["beta", "alpha"])
    #expect(rows.map(\.link.project) == [project.standardizedFileURL.path, project.standardizedFileURL.path])
  }
}
