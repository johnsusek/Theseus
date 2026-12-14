import Foundation
import StatsSnapshot
import Testing
@testable import ClaudeWorkspace

@Suite struct StatsTests {
  let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  func lines(_ rows: [[String: Any]]) throws -> Data {
    Data(try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }.joined().utf8)
  }

  func prompt(_ time: String) -> [String: Any] {
    ["type": "user", "timestamp": time, "turnPosition": ["promptIndex": 0, "turnIndex": 1], "message": ["role": "user", "content": "go"]]
  }

  func reply(_ time: String, id: String, model: String = "claude-opus-5-5", content: [[String: Any]] = []) -> [String: Any] {
    ["type": "assistant", "timestamp": time, "message": ["id": id, "model": model, "content": content, "usage": ["input_tokens": 10, "cache_read_input_tokens": 80, "cache_creation_input_tokens": 10]]]
  }

  func result(_ time: String, toolUseId: String, isError: Bool = false, source: String = "config") -> [String: Any] {
    ["type": "user", "timestamp": time, "permissionDecision": ["decision": "accept", "source": source], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": toolUseId, "is_error": isError, "content": "ok"]]]]
  }

  @Test func countsTokensOncePerReply() throws {
    let data = try lines([prompt("2026-12-01T10:00:00Z"), reply("2026-12-01T10:00:01Z", id: "msg_1"), reply("2026-12-01T10:00:02Z", id: "msg_1"), reply("2026-12-01T10:00:03Z", id: "msg_2", model: "<synthetic>")])
    let day = TranscriptStats.fold(data, isAgent: false, calendar: calendar).days["2026-12-01"]
    #expect(day?.tokens == ["claude-opus-5-5": DayStats.Tokens(replies: 1, input: 10, output: 0, cacheRead: 80, cacheWrite: 10, thinking: 0)])
  }

  @Test func turnTimeSkipsAnswersAndCapsGaps() throws {
    let bash: [String: Any] = ["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": "cd /tmp && git push origin main"]]
    let data = try lines([
      prompt("2026-12-01T10:00:00Z"),
      reply("2026-12-01T10:00:10Z", id: "msg_1", content: [bash]),
      // Five minutes waiting on the user is skipped.
      result("2026-12-01T10:05:10Z", toolUseId: "toolu_1", source: "user_temporary"),
      reply("2026-12-01T10:05:20Z", id: "msg_2"),
      // An answered question is skipped too, and is not a permission prompt.
      ["type": "user", "timestamp": "2026-12-01T10:07:20Z", "permissionDecision": ["decision": "accept", "source": "user_temporary"], "toolUseResult": ["answers": ["Q": "A"]], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_9", "content": "A"]]]],
      reply("2026-12-01T10:07:30Z", id: "msg_5"),
      // A two-hour gap counts 30 minutes.
      reply("2026-12-01T12:05:20Z", id: "msg_3"),
      prompt("2026-12-01T13:00:00Z"),
      reply("2026-12-01T13:00:30Z", id: "msg_4")
    ])
    let day = TranscriptStats.fold(data, isAgent: false, calendar: calendar).days["2026-12-01"]
    #expect(day?.turnSeconds == [10 + 10 + 10 + 1800, 30])
    #expect(day?.permissionPrompts == 1)
    #expect(day?.askedCommands == ["git push": 1])
  }

  @Test func turnCrossingMidnightCountsForItsFirstDay() throws {
    let data = try lines([prompt("2026-12-01T23:59:00Z"), reply("2026-12-02T00:01:00Z", id: "msg_1")])
    let days = TranscriptStats.fold(data, isAgent: false, calendar: calendar).days
    #expect(days["2026-12-01"]?.turnSeconds == [120])
    #expect(days["2026-12-02"]?.turnSeconds ?? [] == [])
  }

  @Test func agentFilesCountToolsButNotTurns() throws {
    let read: [String: Any] = ["type": "tool_use", "id": "toolu_2", "name": "Read", "input": ["file_path": "/tmp/a"]]
    let data = try lines([prompt("2026-12-01T10:00:00Z"), reply("2026-12-01T10:00:05Z", id: "msg_1", content: [read]), result("2026-12-01T10:00:06Z", toolUseId: "toolu_2", isError: true), result("2026-12-01T10:00:07Z", toolUseId: "toolu_3")])
    let day = TranscriptStats.fold(data, isAgent: true, calendar: calendar).days["2026-12-01"]
    #expect(day?.turnSeconds == [])
    #expect(day?.toolResults == 2)
    #expect(day?.toolErrors == 1)
  }

  @Test func commandKeyDropsLeadingCd() throws {
    #expect(TranscriptStats.commandKey("cd ~/Code/x && npm run build --watch") == "npm run")
    #expect(TranscriptStats.commandKey("  ls") == "ls")
  }

  @Test func resumedFoldMatchesWholeFold() throws {
    let call = ["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": "ls"]] as [String: Any]
    let first = try lines([prompt("2026-12-01T10:00:00Z"), reply("2026-12-01T10:00:05Z", id: "msg_1", content: [call])])
    let second = try lines([result("2026-12-01T10:00:20Z", toolUseId: "toolu_1"), reply("2026-12-01T10:00:30Z", id: "msg_1"), reply("2026-12-01T10:00:40Z", id: "msg_2")])
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file) } }

    // The first fold sees a line still being written, which waits for the next.
    try (first + second.prefix(10)).write(to: file)
    let saved = try TranscriptStats.fold(file, from: nil, calendar: calendar)
    #expect(saved.offset == first.count)

    try (first + second).write(to: file)
    let resumed = try TranscriptStats.fold(file, from: saved, calendar: calendar)
    let whole = TranscriptStats.fold(first + second, isAgent: false, calendar: calendar)
    #expect(resumed.fold.days == whole.days)
    #expect(resumed.fold.days["2026-12-01"]?.tools["Bash"]?.calls == 1)
    #expect(resumed.calls.isEmpty)
  }

  @Test func cachedStateReportsAnOpenTurnAfterTranscriptDeletion() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let projects = root.appending(path: "projects")
    let cache = root.appending(path: "cache")
    let transcript = projects.appending(path: "session.jsonl")
    let now = try Date("2026-12-01T12:00:00Z", strategy: .iso8601)
    try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try lines([prompt("2026-12-01T10:00:00Z"), reply("2026-12-01T10:00:15Z", id: "msg_1")]).write(to: transcript)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: transcript.path)
    let snapshot = await StatsCollector(folder: cache, projectsDirectory: projects).snapshot(now: now, calendar: calendar)
    let files = try FileManager.default.contentsOfDirectory(at: cache.appending(path: "files"), includingPropertiesForKeys: nil)
    let file = try #require(files.first)
    let record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(record["state"] != nil)
    #expect(record["days"] == nil)
    #expect(record["buckets"] == nil)
    #expect(record["turns"] == nil)

    try FileManager.default.removeItem(at: transcript)
    let reloaded = await StatsCollector(folder: cache, projectsDirectory: projects).snapshot(now: now, calendar: calendar)
    #expect(snapshot.efficiency?.tiles.first { $0.kind == .medianTurn }?.value == 15)
    #expect(reloaded.efficiency?.tiles.first { $0.kind == .medianTurn }?.value == 15)
  }

  @Test func efficiencyUsesSevenDaysAndFourteenDaySeries() throws {
    let today = Date(timeIntervalSince1970: 1_796_000_000)
    let keys = SnapshotBuilder.dayKeys(14, endingAt: today, calendar: calendar)
    var recent = DayStats()
    recent.toolResults = 10
    recent.toolErrors = 1
    recent.turnSeconds = [10, 30, 20]
    recent.askedCommands = ["git push": 2, "Write": 3]
    recent.permissionPrompts = 5
    var old = DayStats()
    old.toolResults = 10
    old.toolErrors = 10
    let section = SnapshotBuilder.efficiency([keys[13]: recent, keys[0]: old], today: today, calendar: calendar)
    let failures = section.tiles.first { $0.kind == .toolFailures }
    #expect(failures?.value == 0.1)
    #expect(failures?.series.count == 14)
    #expect(failures?.series.first == 1)
    #expect(failures?.series[1] == nil)
    #expect(section.tiles.first { $0.kind == .medianTurn }?.value == 20)
    #expect(section.tiles.first { $0.kind == .cacheHits }?.value == nil)
    #expect(section.mostAsked == [AskedCommand(command: "Write", count: 3), AskedCommand(command: "git push", count: 2)])
  }

  /// Times a full scan of the real transcripts; runs only with STATS_PROBE set.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["STATS_PROBE"] != nil)) func probeRealTranscripts() async throws {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["STATS_PROBE"]!)
    let start = Date.now
    let snapshot = await StatsCollector(folder: folder).snapshot()
    let first = Date.now.timeIntervalSince(start)
    let again = Date.now
    _ = await StatsCollector(folder: folder).snapshot()
    print("probe: first \(first)s, cached \(Date.now.timeIntervalSince(again))s")
    print(String(data: try JSONEncoder().encode(snapshot), encoding: .utf8)!)
    let report = await StatsCollector(folder: folder).report()

    for row in report.rows { print("probe: \(row.stat) \(row.values.sorted { $0.key.days < $1.key.days }.map(\.value))") }

    for breakdown in report.breakdowns[.week] ?? [] { print("probe: \(breakdown.kind) \(breakdown.rows.prefix(5).map { "\($0.name)=\($0.values)" })") }
  }
}
