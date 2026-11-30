import Foundation
import Testing

@MainActor
@Suite struct PreviewServerTests {
  private func project(_ launchFile: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "PreviewServerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appending(path: ".claude"), withIntermediateDirectories: true)
    try Data(launchFile.utf8).write(to: PreviewServers.file(in: folder))
    return folder
  }

  @Test func readsTheDesktopAppsFieldsAndComments() throws {
    let folder = try project("""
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
    let configurations = try PreviewServers.configurations(in: folder)

    #expect(configurations.map(\.name) == ["web", "api", "app"])
    #expect(configurations.map(\.command) == [["npm", "run", "dev"], ["node", "server.js", "--watch"], nil])
    #expect(configurations.map(\.address) == ["http://localhost:5173", "http://localhost:3000", "https://app.localhost:3000"])
    #expect(configurations[0].env == ["MODE": "dev"])
  }

  @Test func namesTheFileWhenItIsMissingOrBroken() throws {
    let missing = FileManager.default.temporaryDirectory.appending(path: "PreviewServerTests-none")

    #expect(throws: ToolFailure.self) { try PreviewServers.configurations(in: missing) }
    #expect(throws: ToolFailure.self) { try PreviewServers.configurations(in: try project("{\"configurations\": [{}]}")) }
  }

  @Test func aServerThatQuitsReadsAsFailedAndOneStoppedDoesNot() async throws {
    let folder = try project("""
      {"configurations": [
        {"name": "broken", "runtimeExecutable": "sh", "runtimeArgs": ["-c", "echo boom; exit 3"], "port": 48211},
        {"name": "files", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "48212"], "port": 48212}
      ]}
      """)
    let runner = PreviewServers()
    var failures: [String] = []
    runner.onFailure = { failures.append($0.name) }

    await #expect(throws: ToolFailure.self) { try await runner.start("broken", in: folder) }

    let broken = try #require(runner.server(named: "broken", in: folder))
    #expect(broken.failed && broken.needsAttention && broken.exitCode == 3)
    #expect(broken.menuStatus(now: .now)?.hasPrefix("Exit 3 after") == true)
    #expect(runner.logText(broken, lines: 1, onlyErrors: false, search: nil) == "boom")
    #expect(failures == ["broken"])

    let files = try await runner.start("files", in: folder)
    #expect(files.isReady && files.isRunning)
    #expect(try await runner.start("files", in: folder) === files)
    #expect(ServerActivity(servers: [broken, files]).runningCount == 1)
    #expect(ServerActivity(servers: [broken, files]).status == "broken quit")

    runner.stopAll(in: folder)
    await runner.wait(for: files, limit: .seconds(10))
    #expect(!files.isRunning && !files.failed && files.menuStatus(now: .now) == nil)
    #expect(failures == ["broken"])

    broken.dismiss()
    #expect(ServerActivity(servers: [broken, files]).status == nil)
  }

  @Test func durationsDropFractionsPastTenSeconds() {
    #expect(durationText(.milliseconds(40)) == "0.0s")
    #expect(durationText(.milliseconds(9940)) == "9.9s")
    #expect(durationText(.seconds(10)) == "10s")
    #expect(durationText(.seconds(3599)) == "59m 59s")
    #expect(durationText(.seconds(7384)) == "2h 3m")
  }
}
