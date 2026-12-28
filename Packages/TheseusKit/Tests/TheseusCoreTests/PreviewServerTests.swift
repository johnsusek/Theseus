import Foundation
import Testing
import TheseusCore

// The tests share ports and the log folder, where each runner numbers its logs from 1.
@MainActor
@Suite(.serialized) struct PreviewServerTests {
  private func project(_ launchFile: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "PreviewServerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appending(path: ".claude"), withIntermediateDirectories: true)
    try Data(launchFile.utf8).write(to: LaunchFiles(folder).launchFile)
    return folder
  }

  private func records() -> URL { FileManager.default.temporaryDirectory.appending(path: "PreviewServerTests-records-\(UUID().uuidString)") }

  @Test func theLastUnwatchReleasesTheProjectsStreams() async throws {
    let folder = try project(#"{"version": "0.0.1", "configurations": [{"name": "dev", "runtimeExecutable": "npm"}]}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let runner = PreviewServers(records: records())
    let before = openTreeStreams.withLock { $0 }

    runner.watch(folder)
    runner.watch(folder)
    try await waitFor { openTreeStreams.withLock { $0 } == before + 2 }

    runner.unwatch(folder)
    #expect(runner.offers[folder.standardizedFileURL] != nil)

    runner.unwatch(folder)
    #expect(runner.offers[folder.standardizedFileURL] == nil)
    try await waitFor { openTreeStreams.withLock { $0 } == before }
  }

  private func waitFor(_ condition: () -> Bool, limit: Duration = .seconds(5)) async throws {
    let deadline = ContinuousClock.now + limit

    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }

    #expect(condition())
  }

  @Test func aServerThatQuitsReadsAsFailedAndOneStoppedDoesNot() async throws {
    let folder = try project("""
      {"configurations": [
        {"name": "broken", "runtimeExecutable": "sh", "runtimeArgs": ["-c", "echo boom; exit 3"], "cwd": "${workspaceFolder}", "port": 48211},
        {"name": "files", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "48212"], "port": 48212}
      ]}
      """)
    let runner = PreviewServers(records: records())
    var failures: [String] = []
    runner.onFailure = { failures.append($0.name) }

    await #expect(throws: ToolFailure.self) {
      try await runner.start("broken", in: folder) { name, command, directory, _ in
        #expect(name == "broken")
        #expect(command == ["sh", "-c", "echo boom; exit 3"])
        #expect(directory.path == folder.resolvingSymlinksInPath().path)
        let file = LaunchFiles(folder).launchFile
        let changed = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "echo boom", with: "echo changed")
        try Data(changed.utf8).write(to: file)
      }
    }

    let broken = try #require(runner.run(.server("broken"), in: folder))
    #expect(broken.failed && broken.needsAttention && broken.exitCode == 3)
    #expect(broken.menuStatus(now: .now)?.hasPrefix("Exit 3 after") == true)
    #expect(await ServerLog(broken.log).tail(lines: 3, onlyErrors: false, search: nil) == "boom\n\n# broken exited (3) before http://localhost:48211 answered.")
    #expect(failures == ["broken"])

    async let firstStart = runner.start("files", in: folder)
    async let secondStart = runner.start("files", in: folder)
    let (files, sameServer) = try await (firstStart, secondStart)
    #expect(files.isReady && files.isRunning)
    #expect(files === sameServer)
    #expect(try await runner.start("files", in: folder) === files)
    #expect(try runner.server(files.id, in: folder) === files)
    #expect(throws: ToolFailure.self) { try runner.server(files.id, in: folder.appending(path: "other-project")) }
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

  @Test func aStartThatFailsSaysWhyInItsLog() async throws {
    let folder = try project("""
      {"configurations": [
        {"name": "taken", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "48215"], "port": 48216, "autoPort": false},
        {"name": "holder", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "48216"], "port": 48216}
      ]}
      """)
    let runner = PreviewServers(records: records())
    let holder = try await runner.start("holder", in: folder)

    await #expect(throws: ToolFailure.self) { try await runner.start("taken", in: folder) }

    let taken = try #require(runner.run(.server("taken"), in: folder))
    #expect(taken.failed && !taken.isRunning && taken.processId == nil)
    #expect(taken.startFailure?.contains("already answers") == true)
    #expect(await ServerLog(taken.log).tail(lines: 1, onlyErrors: false, search: nil).contains("already answers"))

    runner.stop(holder)
    await runner.wait(for: holder, limit: .seconds(10))
    #expect(!holder.failed)
  }

  @Test func quittingKillsEveryServerAndClearsTheRecord() async throws {
    let folder = try project("""
      {"configurations": [{"name": "stubborn", "runtimeExecutable": "sh", "runtimeArgs": ["-c", "trap '' TERM; python3 -m http.server 48213"], "port": 48213}]}
      """)
    let directory = records()
    let runner = PreviewServers(records: directory)
    let server = try await runner.start("stubborn", in: folder)
    let group = try #require(server.processId)
    let record = directory.appending(path: "\(getpid()).json")

    #expect(FileManager.default.fileExists(atPath: record.path))

    let clock = ContinuousClock()
    let quitTime = await clock.measure { await runner.stopForQuit(grace: .milliseconds(500)) }

    #expect(quitTime < .seconds(2))
    #expect(try await groupEnds(group))
    #expect(!FileManager.default.fileExists(atPath: record.path))
    await runner.wait(for: server, limit: .seconds(5))
    #expect(!server.isRunning && !server.failed)
  }

  @Test func aLaterLaunchStopsWhatACrashedRunLeft() async throws {
    let folder = try project("""
      {"configurations": [{"name": "files", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "48214"], "port": 48214}]}
      """)
    let directory = records()
    let crashed = PreviewServers(records: directory)
    let server = try await crashed.start("files", in: folder)
    let group = try #require(server.processId)
    let record = directory.appending(path: "\(getpid()).json")

    // A record whose owner still runs is another Theseus's, and is left alone.
    PreviewServers(records: directory).stopLeftovers()
    try await Task.sleep(for: .milliseconds(500))
    #expect(kill(-group, 0) == 0)

    // Its owner's start time no longer matches, as when that run is gone and a new process has its id.
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
    var owner = try #require(json["owner"] as? [String: Any])
    owner["started"] = 0
    json["owner"] = owner
    try JSONSerialization.data(withJSONObject: json).write(to: record)

    PreviewServers(records: directory).stopLeftovers()
    #expect(try await groupEnds(group))
    #expect(!FileManager.default.fileExists(atPath: record.path))
  }

  private func tasksProject(_ tasksFile: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "PreviewServerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appending(path: ".vscode"), withIntermediateDirectories: true)
    try Data(tasksFile.utf8).write(to: LaunchFiles(folder).tasksFile)
    return folder
  }

  @Test func aTaskThatExitsZeroIsDoneAndOneThatFailsIsNot() async throws {
    let folder = try tasksProject("""
      {"version": "2.0.0", "tasks": [
        {"label": "ok", "type": "shell", "command": "echo done in ${workspaceFolder}"},
        {"label": "bad", "type": "shell", "command": "exit 2"}
      ]}
      """)
    let runner = PreviewServers(records: records())
    let ok = try await runner.runTask("ok", in: folder)
    #expect(ok.job == .task("ok") && ok.url == nil && ok.isReady)

    await runner.wait(for: ok, limit: .seconds(10))
    #expect(!ok.isRunning && !ok.failed && ok.exitCode == 0)
    #expect(ok.menuStatus(now: .now)?.hasPrefix("Done in") == true)
    #expect(await ServerLog(ok.log).tail(lines: 1, onlyErrors: false, search: nil) == "done in \(folder.standardizedFileURL.path)")

    let bad = try await runner.runTask("bad", in: folder)
    await runner.wait(for: bad, limit: .seconds(10))
    #expect(bad.failed && bad.exitCode == 2)
    await #expect(throws: ToolFailure.self) { try await runner.start("ok", in: folder) }
  }

  @Test func aTaskRunsWithItsValuesAndLogsNoPassword() async throws {
    let folder = try tasksProject(#"""
      {"tasks": [{"label": "greet", "type": "shell", "command": "test ${input:token} = secret && echo", "args": ["hello ${name}"]}],
       "inputs": [{"id": "token", "type": "promptString", "password": true}]}
      """#)
    let runner = PreviewServers(records: records())
    await #expect(throws: ToolFailure.self) { try await runner.runTask("greet", in: folder) }
    #expect(runner.runs.isEmpty)

    let run = try await runner.runTask("greet", in: folder, values: ["name": "Ann  Lee", "input:token": "secret"])
    await runner.wait(for: run, limit: .seconds(10))
    #expect(run.succeeded)
    #expect(await ServerLog(run.log).tail(lines: 1, onlyErrors: false, search: nil) == "hello Ann  Lee")
    #expect(run.commandLine?.contains("••••") == true && run.commandLine?.contains("secret = secret") == false)
  }

  @Test func serverAndTaskWithSameNameCanStartConcurrently() async throws {
    let port = try #require(PreviewServers.freePort())
    let folder = try project("""
      {"configurations": [{"name": "build", "runtimeExecutable": "python3", "runtimeArgs": ["-m", "http.server", "\(port)"], "port": \(port)}]}
      """)
    try FileManager.default.createDirectory(at: folder.appending(path: ".vscode"), withIntermediateDirectories: true)
    try Data(#"{"tasks": [{"label": "build", "type": "shell", "command": "echo task-output"}]}"#.utf8).write(to: LaunchFiles(folder).tasksFile)
    let runner = PreviewServers(records: records())
    defer { runner.stopAll(in: folder) }

    async let serverStart = runner.start("build", in: folder)
    async let taskStart = runner.runTask("build", in: folder)
    let (server, task) = try await (serverStart, taskStart)

    #expect(runner.run(.server("build"), in: folder) === server)
    #expect(runner.run(.task("build"), in: folder) === task)
    #expect(server.url?.port == port && task.url == nil)
    #expect(server.id != task.id && server.log != task.log)
    #expect(throws: ToolFailure.self) { try runner.server(task.id, in: folder) }
    await runner.wait(for: task, limit: .seconds(10))
    #expect(task.succeeded && server.isRunning)
    #expect(await ServerLog(task.log).tail(lines: 1, onlyErrors: false, search: nil) == "task-output")

    runner.stop(server)
    await runner.wait(for: server, limit: .seconds(10))
  }
}
