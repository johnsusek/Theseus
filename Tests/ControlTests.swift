import ClaudeEngine
import Foundation
import Testing

struct ControlTests {
  let build = Control(id: "build", title: "Build", kind: .button, command: "./build.sh {config} {clean} --name {name}", symbol: "hammer", params: [
    Control.Param(name: "config", type: .enum, options: ["Debug", "Release"], default: "Debug"),
    Control.Param(name: "clean", type: .bool, text: "--clean"),
    Control.Param(name: "name", type: .string)
  ])

  @Test func validControlHasNoProblems() {
    #expect(build.problems.isEmpty)
    #expect(Control(id: "dev-server", title: "Dev Server", kind: .toggle, command: "npm run dev -- --port ${PORT:-5173}", url: "http://localhost:5173").problems.isEmpty)
  }

  @Test func problemsNameWhatToFix() {
    #expect(Control(id: "Build Me", title: "Build", kind: .button, command: "make").problems == ["id \"Build Me\" must be a lowercase slug, such as build or dev-server."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "  ").problems == ["command is empty."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make {target}").problems == ["command uses {target}, but no param has that name."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make", params: [Control.Param(name: "target", type: .string)]).problems == ["param target has no {target} in the command."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "echo \"{name}\"", params: [Control.Param(name: "name", type: .string)]).problems == ["{name} is inside quotes; write it bare, since Theseus quotes the value itself."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make {mode}", params: [Control.Param(name: "mode", type: .enum, options: ["a"], default: "b")]).problems == ["param mode defaults to \"b\", which is not one of its options."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make {fast}", params: [Control.Param(name: "fast", type: .bool)]).problems == ["param fast is a bool without text, the command text inserted while it is on."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make", url: "http://localhost:1").problems == ["url is only for toggles."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make", directory: "../other").problems == ["directory \"../other\" must be relative to the project and inside it."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make", symbol: "not-a-symbol-name").problems == ["symbol \"not-a-symbol-name\" is not an SF Symbol name."])
    #expect(Control(id: "build", title: "Build", kind: .button, command: "make {target}", params: [Control.Param(name: "target", title: " ", type: .string)]).problems == ["param target has an empty title; leave title out to show the name."])
  }

  @Test func paramTitlesRoundTripAndLeaveTheHash() throws {
    var titled = build
    titled.params[0].title = "Configuration"
    let text = ControlFile.text([titled])

    #expect(try ControlFile.controls(from: Data(text.utf8)) == [titled])
    #expect(text.contains("\"name\": \"config\",\n          \"title\": \"Configuration\",\n          \"type\": \"enum\""))

    var retitled = titled
    retitled.params[0].title = "Build Configuration"
    #expect(retitled.approvalHash == titled.approvalHash)
    #expect(titled.approvalHash == build.approvalHash)
  }

  @Test func boolMayStartOn() throws {
    let release = Control(id: "release", title: "Release", kind: .button, command: "./release.sh {dry_run}", params: [Control.Param(name: "dry_run", type: .bool, default: "true", text: "--dry-run")])
    var off = release
    off.params[0].default = nil

    #expect(release.problems.isEmpty)
    #expect(try release.rendered([:]) == "./release.sh --dry-run")
    #expect(try release.rendered(["dry_run": "false"]) == "./release.sh ")
    #expect(try off.rendered([:]) == "./release.sh ")
    #expect(release.approvalHash != off.approvalHash)

    off.params[0].default = "yes"
    #expect(off.problems == ["param dry_run defaults to \"yes\", but a bool's default is true or false."])
  }

  // The permission handler runs this same decoding to deny a bad definition before the user sees a card.
  @Test func toolInputIsValidatedOnItsOwn() throws {
    func problems(_ json: String) -> String? {
      do {
        _ = try ControlFile.control(from: Data(json.utf8))
        return nil
      } catch {
        return error.localizedDescription
      }
    }

    #expect(problems(#"{"id": "build", "title": "Build", "kind": "button", "command": "make"}"#) == nil)
    #expect(problems(#"{"id": "Bad ID", "title": "X", "kind": "button", "command": "echo '{missing}'"}"#) == "Bad ID: id \"Bad ID\" must be a lowercase slug, such as build or dev-server.\nBad ID: command uses {missing}, but no param has that name.\nBad ID: {missing} is inside quotes; write it bare, since Theseus quotes the value itself.")
    #expect(problems(#"{"id": "build", "title": "Build", "kind": "button"}"#) == "missing command.")
  }

  @Test func duplicateIdsFailTheWholeList() {
    #expect(throws: ControlError.self) { try Control.validate([build, build]) }
    #expect(throws: Never.self) { try Control.validate([build]) }
  }

  @Test func placeholdersSkipShellSyntax() {
    let names = Control.placeholders(in: "awk '{print $1}' ${HOME} {a,b} \\{x} {real} '{quoted}'").map { "\($0.name) \($0.isQuoted)" }
    #expect(names == ["real false", "quoted true"])
  }

  @Test func renderingQuotesValuesAndUsesDefaults() throws {
    #expect(try build.rendered([:]) == "./build.sh Debug  --name ''")
    #expect(try build.rendered(["config": "Release", "clean": "true", "name": "it's; rm -rf ~"]) == "./build.sh Release --clean --name 'it'\\''s; rm -rf ~'")
    #expect(try build.rendered(["name": "$(whoami)"]) == "./build.sh Debug  --name '$(whoami)'")
    #expect(throws: ControlError.self) { try build.rendered(["config": "Profile"]) }
    #expect(throws: ControlError.self) { try build.rendered(["clean": "yes"]) }
    #expect(throws: ControlError.self) { try build.rendered(["other": "x"]) }
  }

  @Test func quotingLeavesSafeWordsBare() {
    #expect(shellQuoted("src/main.swift") == "src/main.swift")
    #expect(shellQuoted("") == "''")
    #expect(shellQuoted("a b") == "'a b'")
    #expect(shellQuoted("*") == "'*'")
  }

  @Test func hashCoversWhatRunsOnly() {
    var relabeled = build
    relabeled.title = "Build It"
    relabeled.symbol = nil
    relabeled.help = "Builds."
    #expect(relabeled.approvalHash == build.approvalHash)

    var changed = build
    changed.command += " --verbose"
    #expect(changed.approvalHash != build.approvalHash)

    var moved = build
    moved.directory = "app"
    #expect(moved.approvalHash != build.approvalHash)

    var widened = build
    widened.params[0].options?.append("Profile")
    #expect(widened.approvalHash != build.approvalHash)
  }

  @Test func fileRoundTripsInAFixedShape() throws {
    let server = Control(id: "dev", title: "Dev Server", kind: .toggle, command: "npm run dev", group: "Run", url: "http://localhost:5173")
    let text = ControlFile.text([build, server])

    #expect(try ControlFile.controls(from: Data(text.utf8)) == [build, server])
    #expect(text == """
      {
        "controls": [
          {
            "id": "build",
            "title": "Build",
            "kind": "button",
            "symbol": "hammer",
            "command": "./build.sh {config} {clean} --name {name}",
            "params": [
              {
                "name": "config",
                "type": "enum",
                "options": ["Debug", "Release"],
                "default": "Debug"
              },
              {
                "name": "clean",
                "type": "bool",
                "text": "--clean"
              },
              {
                "name": "name",
                "type": "string"
              }
            ]
          },
          {
            "id": "dev",
            "title": "Dev Server",
            "kind": "toggle",
            "group": "Run",
            "command": "npm run dev",
            "url": "http://localhost:5173"
          }
        ]
      }

      """)
  }

  @Test func fileErrorsSayWhere() {
    func error(_ text: String) -> String? {
      do {
        _ = try ControlFile.controls(from: Data(text.utf8))
        return nil
      } catch {
        return error.localizedDescription
      }
    }

    #expect(error(#"{"controls": [{"id": "a", "title": "A", "kind": "button"}]}"#) == "at controls[0]: missing command.")
    #expect(error(#"{"controls": [{"id": "a", "title": "A", "kind": "button", "comand": "x", "command": "x"}]}"#)?.hasPrefix("at controls[0]: unknown key comand") == true)
    #expect(error(#"{"controls": [{"id": "a", "title": "A", "kind": "script", "command": "x"}]}"#)?.hasPrefix("at controls[0].kind: ") == true)
    #expect(error(#"{"controls": [{"id": "a", "title": "A", "kind": "button", "command": "make {x}"}]}"#) == "a: command uses {x}, but no param has that name.")
    #expect(error("{") != nil)
  }

  @Test func transcriptWordsControlCalls() {
    let card = PermissionPrompt(toolName: "mcp__theseus__set_control", displayName: nil, input: ["id": "build", "title": "Build", "command": "make\n", "directory": "app"], description: nil, suggestions: [], projectName: "Theseus", fileExists: false)

    #expect(card.title == "Save control Build?")
    #expect(card.body == .code("cd app\nmake"))
    #expect(card.checkbox == nil)
    #expect(toolActivity("mcp__theseus__set_control", input: ["title": "Build"]) == "Saving control Build")
    #expect(toolPhrase(for: phraseNames("mcp__theseus__run_control", input: ["id": "dev", "action": "start"])[0]).past == "Started")
    #expect(toolSummary([("mcp__theseus__run_control", "build"), ("mcp__theseus__run_control/stop", "dev")]) == "Ran build, stopped dev")
  }

  @Test @MainActor func approvalsPersistPerProject() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "control-approvals-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }

    let project = URL(filePath: "/tmp/project")
    let command = try build.rendered([:])
    let approved = build.approvalHash(command: command, directory: project)
    ControlApprovals(file: file).approve(approved, in: project)

    let reread = ControlApprovals(file: file)
    var changed = build
    changed.command = "rm -rf ~"
    let otherCommand = try build.rendered(["config": "Release"])
    #expect(reread.isApproved(approved, in: project))
    #expect(!reread.isApproved(approved, in: URL(filePath: "/tmp/clone")))
    #expect(!reread.isApproved(changed.approvalHash(command: changed.command, directory: project), in: project))
    #expect(!reread.isApproved(build.approvalHash(command: otherCommand, directory: project), in: project))
    #expect(!reread.isApproved(build.approvalHash(command: command, directory: project.appending(path: "subfolder")), in: project))
  }
}
