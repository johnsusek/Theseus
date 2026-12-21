import ClaudeWorkspace
import Foundation
import StatsSnapshot
import Testing
import Usage

@Suite struct LargeContextTests {
  private func reply(_ date: String, context: Int, sidechain: Bool = false) -> String {
    #"{"type":"assistant","isSidechain":\#(sidechain),"timestamp":"\#(date)","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":\#(context - 10),"cache_creation_input_tokens":0}}}"#
  }

  @Test func findsPeaksAndReadsOnlyNewLines() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let project = root.appending(path: "-Users-me-Code-App")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {
        Issue.record(error)
      }
    }

    let now = try Date("2026-12-15T12:00:00Z", strategy: .iso8601)
    let file = project.appending(path: "abc.jsonl")
    let head = #"{"type":"user","cwd":"/Users/me/Code/App","timestamp":"2026-12-01T10:00:00Z","message":{"role":"user","content":"Plan the port"}}"#
    let lines = [head, reply("2026-12-01T10:01:00Z", context: 900_000), reply("2026-12-14T10:01:00Z", context: 250_000), reply("2026-12-14T11:00:00Z", context: 150_000), reply("2026-12-14T11:30:00Z", context: 600_000, sidechain: true)]
    try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    var scanner = LargeContextScanner(projectsDirectory: root, label: Workspace.label(ofTranscript:))

    // The 900k reply is older than 7 days and the sidechain's is a subagent's, so neither counts.
    let first = scanner.scan(titles: [:], now: now)
    #expect(first.map(\.peak) == [250_000])
    #expect(first.first?.title == "Plan the port")
    #expect(first.first?.project == "App")

    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((reply("2026-12-15T11:00:00Z", context: 310_000) + "\n").utf8))
    try handle.close()
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(1)], ofItemAtPath: file.path)

    let second = scanner.scan(titles: ["abc": "Renamed"], now: now)
    #expect(second.map(\.peak) == [310_000])
    #expect(second.first?.title == "Renamed")

    // An atomic replacement of the same size, then a same-size rewrite in place, are each read again from the start.
    let replaced = [head, reply("2026-12-14T10:01:00Z", context: 270_000)].joined(separator: "\n") + "\n"
    let padded = replaced + String(repeating: " ", count: try Data(contentsOf: file).count - replaced.utf8.count - 1) + "\n"
    try padded.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(2)], ofItemAtPath: file.path)
    #expect(scanner.scan(titles: [:], now: now).map(\.peak) == [270_000])

    let spaces = String(repeating: " ", count: padded.utf8.count - replaced.utf8.count - 1)
    let rewritten = head + "\n" + spaces + "\n" + reply("2026-12-14T10:01:00Z", context: 280_000) + "\n"
    let writer = try FileHandle(forWritingTo: file)
    try writer.write(contentsOf: Data(rewritten.utf8))
    try writer.close()
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(3)], ofItemAtPath: file.path)
    #expect(scanner.scan(titles: [:], now: now).map(\.peak) == [280_000])
  }
}
