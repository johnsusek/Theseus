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
}
