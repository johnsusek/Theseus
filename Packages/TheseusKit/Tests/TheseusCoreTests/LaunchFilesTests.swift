import Foundation
import Testing
@testable import TheseusCore

struct LaunchFilesTests {
  private func project(launch: String? = nil, tasks: String? = nil) throws -> LaunchFiles {
    let files = LaunchFiles(FileManager.default.temporaryDirectory.appending(path: "LaunchFilesTests-\(UUID().uuidString)"))

    for (file, text) in [(files.launchFile, launch), (files.tasksFile, tasks)] {
      guard let text else { continue }

      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    return files
  }

  @Test func readsTheDesktopAppsFieldsAndComments() throws {
    let files = try project(launch: """
      {
        // The desktop app takes comments.
        "version": "0.0.1",
        "configurations": [
          {"name": "web", "runtimeExecutable": "npm", "runtimeArgs": ["run", "dev"], "port": 5173, "cwd": "site", "env": {"MODE": "dev"}},
          {"name": "api", "program": "server.js", "args": ["--watch"]},
          {"name": "app", "url": "https://app.localhost:3000"},
        ]
      }
      """)
    let configurations = try files.configurations()

    #expect(configurations.map(\.name) == ["web", "api", "app"])
    #expect(configurations.map(\.command) == [["npm", "run", "dev"], ["node", "server.js", "--watch"], nil])
    #expect(configurations.map(\.address) == ["http://localhost:5173", "http://localhost:3000", "https://app.localhost:3000"])
    #expect(configurations[0].env == ["MODE": "dev"])
    #expect(configurations[0].directory(in: files.project).path == files.project.appending(path: "site").resolvingSymlinksInPath().path)
  }

  @Test func namesTheFileWhenItIsMissingOrBroken() throws {
    let missing = LaunchFiles(FileManager.default.temporaryDirectory.appending(path: "LaunchFilesTests-none"))

    #expect(throws: ToolFailure.self) { try missing.configurations() }
    #expect(throws: ToolFailure.self) { try missing.tasks() }
    #expect(throws: ToolFailure.self) { try project(launch: "{\"configurations\": [{}]}").configurations() }
  }

  @Test func commandsRunInTheProjectUnlessTheyNameAFolder() {
    let project = URL(filePath: "/tmp/LaunchFilesTests")

    #expect(LaunchFiles.Configuration(name: "web").directory(in: project).path == project.resolvingSymlinksInPath().path)
    #expect(LaunchFiles.Configuration(name: "web", cwd: "${workspaceFolder}/site").directory(in: project).path == project.appending(path: "site").resolvingSymlinksInPath().path)
    #expect(LaunchFiles.Configuration(name: "web", cwd: "/usr/bin").directory(in: project).path == "/usr/bin")
  }

  @Test func readsVSCodeTasks() throws {
    let files = try project(tasks: """
      {
        // VS Code takes comments too.
        "version": "2.0.0",
        "tasks": [
          {"label": "build", "type": "shell", "command": "make", "args": ["all", "a b", {"value": "it's", "quoting": "strong"}], "options": {"cwd": "app", "env": {"MODE": "dev"}}},
          {"label": "install", "type": "process", "command": "${workspaceFolder}/install.sh", "osx": {"args": ["--mac"]}},
          {"type": "npm", "script": "lint", "path": "web"},
          {"label": "all", "dependsOn": ["build", "install"]},
        ]
      }
      """)
    let tasks = try files.tasks()

    #expect(tasks.map(\.name) == ["build", "install", "npm: lint"])
    #expect(tasks.map(\.command) == [["/bin/zsh", "-c", "make all 'a b' 'it'\\''s'"], ["${workspaceFolder}/install.sh", "--mac"], ["npm", "run", "lint"]])
    #expect(tasks[0].env == ["MODE": "dev"])
    #expect(tasks[0].directory(in: files.project).path == files.project.appending(path: "app").resolvingSymlinksInPath().path)
    #expect(tasks[2].directory(in: files.project).path == files.project.appending(path: "web").resolvingSymlinksInPath().path)
  }

  @Test func findsTheValuesATaskAsksFor() throws {
    let files = try project(tasks: #"""
      {
        "tasks": [
          {"label": "tag", "type": "shell", "command": "VERSION=${VERSION} make ${target}; echo ${HOME} ${MODE} ${VERSION:-none}", "options": {"cwd": "${workspaceFolder}/${folder}", "env": {"MODE": "dev", "NOTE": "${note}"}}},
          {"label": "loop", "type": "shell", "command": "for file in *; do echo ${file}; done; count=1; echo ${count}"},
          {"label": "deploy", "type": "process", "command": "deploy", "args": ["${input:where}", "${input:token}", "${input:other}", "${input:where}"]}
        ],
        "inputs": [
          {"id": "where", "type": "pickString", "description": "Server", "options": ["test", {"label": "Live", "value": "production"}], "default": "production"},
          {"id": "token", "type": "promptString", "description": "Token", "password": true}
        ]
      }
      """#)
    let tasks = try files.tasks()

    #expect(tasks[0].variables.map(\.key) == ["VERSION", "target", "folder", "note"])
    #expect(tasks[1].variables.isEmpty)
    #expect(tasks[2].variables == [
      TaskVariable(key: "input:where", label: "Server", kind: .choice([.init(label: "test", value: "test"), .init(label: "Live", value: "production")]), defaultValue: "production"),
      TaskVariable(key: "input:token", label: "Token", kind: .password),
      TaskVariable(key: "input:other", label: "other")
    ])
  }

  @Test(arguments: [
    ("shell", "echo ${PWD} ${RANDOM} ${OPTARG}", []),
    ("shell", "ls | while IFS= read -r line; do echo ${line}; done", []),
    ("shell", "read first second; echo ${second} ${third}", ["third"]),
    ("shell", ": ${port:=80}; echo ${port}", []),
    ("process", "count=1; echo ${count}", []),
    ("shell", "make tag=v${tag}", ["tag"])
  ])
  func asksOnlyForWhatTheCommandDoesNotSet(type: String, script: String, keys: [String]) throws {
    let files = try project(tasks: #"{"tasks": [{"label": "run", "type": "\#(type)", "command": "bash", "args": ["-c", "\#(script)"]}]}"#)

    #expect(try files.tasks().first?.variables.map(\.key) == keys)
  }

  @Test func fillsAValueInsideAShellDefault() throws {
    let files = try project(tasks: #"{"tasks": [{"label": "run", "type": "shell", "command": "echo ${tag:-${branch}}"}]}"#)
    let task = try #require(try files.tasks().first)

    #expect(task.variables.map(\.key) == ["branch"])
    #expect(try task.filled(with: ["branch": "main"], in: files.project).command.last == "echo ${tag:-main}")
  }

  @Test func fillsValuesBeforeQuotingAndMasksPasswords() throws {
    let files = try project(tasks: #"""
      {
        "tasks": [
          {"label": "greet", "type": "shell", "command": "echo", "args": ["${name}", "${input:token}", "${workspaceFolderBasename}"], "options": {"cwd": "${folder}", "env": {"WHO": "${name}"}}}
        ],
        "inputs": [{"id": "token", "type": "promptString", "password": true}]
      }
      """#)
    let task = try #require(try files.tasks().first)
    let values = ["name": "Ann; it's $HOME", "input:token": "secret", "folder": "app"]
    let filled = try task.filled(with: values, in: files.project)

    #expect(filled.command == ["/bin/zsh", "-c", "echo 'Ann; it'\\''s $HOME' secret \(files.project.lastPathComponent)"])
    #expect(filled.cwd == "app" && filled.env == ["WHO": "Ann; it's $HOME"])
    #expect(try !task.masked(with: values, in: files.project).command.joined().contains("secret"))
    #expect(throws: ToolFailure.self) { try task.filled(with: ["name": "Ann"], in: files.project) }
  }

  @Test func asksForAFolderNameTheEnvironmentAlsoSetsAndQuotesALeadingEquals() throws {
    let files = try project(tasks: #"""
      {"tasks": [{"label": "list", "type": "shell", "command": "ls", "args": ["${name}"], "options": {"cwd": "${folder}", "env": {"folder": "app"}}}]}
      """#)
    let task = try #require(try files.tasks().first)

    #expect(task.variables.map(\.key) == ["name", "folder"])
    #expect(try task.filled(with: ["name": "=nope", "folder": "app"], in: files.project).command == ["/bin/zsh", "-c", "ls '=nope'"])
  }

  @Test func aValueStartsFromTheLastOneThenTheDefault() {
    let text = TaskVariable(key: "name", label: "name", defaultValue: "main")
    let choice = TaskVariable(key: "where", label: "where", kind: .choice([.init(label: "a", value: "a"), .init(label: "b", value: "b")]), defaultValue: "b")

    #expect(text.initialValue(previous: nil) == "main" && text.initialValue(previous: "") == "" && text.initialValue(previous: "next") == "next")
    #expect(choice.initialValue(previous: "a") == "a" && choice.initialValue(previous: "gone") == "b")
    #expect(TaskVariable(key: "token", label: "token", kind: .password).initialValue(previous: "old") == "")
  }
}
