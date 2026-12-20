import Foundation
import Testing
@testable import ClaudeWorkspace

struct OrphanRecoveryTests {
  let launchesURL = FileManager.default.temporaryDirectory.appending(path: "launches-\(UUID().uuidString).json")

  /// Starts a `sleep` whose shell exits at once, so launchd adopts it the way it adopts a nohup'd `claude`.
  func orphan() throws -> Int32 {
    let shell = Process()
    let output = Pipe()
    shell.executableURL = URL(filePath: "/bin/sh")
    shell.arguments = ["-c", "sleep 30 > /dev/null 2>&1 & echo $!"]
    shell.standardOutput = output
    try shell.run()
    shell.waitUntilExit()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  func registration(_ pid: Int32) throws -> SessionRegistration {
    try JSONDecoder().decode(SessionRegistration.self, from: Data(#"{"pid": \#(pid), "sessionId": "s1", "status": "busy"}"#.utf8))
  }

  @Test func leavesAnOrphanThisAppNeverLaunched() async throws {
    let pid = try orphan()
    defer { kill(pid, SIGKILL) }

    let (remaining, cutOff) = await OrphanRecovery.recover([try registration(pid)], launchesURL: launchesURL)

    #expect(remaining.map(\.pid) == [pid])
    #expect(cutOff.isEmpty)
    #expect(kill(pid, 0) == 0)
  }

  @Test func stopsARecordedOrphan() async throws {
    let pid = try orphan()
    defer { kill(pid, SIGKILL) }

    let started = try #require(SessionRegistration.startTime(of: pid))
    try JSONEncoder().encode([OrphanRecovery.Launch(pid: pid, started: started.timeIntervalSince1970)]).write(to: launchesURL)

    let (remaining, cutOff) = await OrphanRecovery.recover([try registration(pid)], launchesURL: launchesURL)

    #expect(remaining.isEmpty)
    #expect(cutOff == ["s1"])
    #expect(OrphanRecovery.readLaunches(launchesURL).isEmpty)
  }

  @Test func recordsItsOwnChildren() async throws {
    let child = Process()
    child.executableURL = URL(filePath: "/bin/sleep")
    child.arguments = ["30"]
    try child.run()
    defer { child.terminate() }

    let (remaining, _) = await OrphanRecovery.recover([try registration(child.processIdentifier)], launchesURL: launchesURL)

    #expect(remaining.map(\.pid) == [child.processIdentifier])
    #expect(OrphanRecovery.readLaunches(launchesURL).map(\.pid) == [child.processIdentifier])
  }
}
