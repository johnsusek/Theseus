import Foundation
import Testing
@testable import ClaudeWorkspace

@Suite struct StatsReportTests {
  let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  func lines(_ rows: [[String: Any]]) -> Data {
    Data(rows.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }.joined(separator: "\n").utf8)
  }

  func fold(_ rows: [[String: Any]], isAgent: Bool = false) -> DayStats {
    TranscriptStats.fold(lines(rows), isAgent: isAgent, calendar: calendar).days["2026-12-01"] ?? DayStats()
  }

  func prompt(_ time: String, origin: String = "sdk") -> [String: Any] {
    ["type": "user", "timestamp": time, "turnPosition": ["promptIndex": 0, "turnIndex": 1], "turnOrigin": origin, "message": ["role": "user", "content": "go"]]
  }

  func use(_ time: String, id: String, name: String, input: [String: Any] = [:]) -> [String: Any] {
    ["type": "assistant", "timestamp": time, "message": ["id": "msg_\(id)", "model": "claude-opus-5-5", "content": [["type": "tool_use", "id": id, "name": name, "input": input]], "usage": ["input_tokens": 1, "output_tokens": 10]]]
  }

  func result(_ time: String, id: String, isError: Bool = false, extra: [String: Any] = [:]) -> [String: Any] {
    ["type": "user", "timestamp": time, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": isError, "content": "ok"]]]].merging(extra) { $1 }
  }

  @Test func promptsCountOnlyPeopleAndSessionsCountTheFirstRow() {
    let day = fold([
      ["type": "system", "timestamp": "2026-12-01T09:59:00Z", "cwd": "/tmp/project"], ["type": "user", "timestamp": "2026-12-02T09:59:00Z", "entrypoint": "claude-desktop"],
      prompt("2026-12-01T10:00:00Z"),
      prompt("2026-12-01T10:01:00Z", origin: "task_notification"),
      prompt("2026-12-01T10:02:00Z", origin: "human")
    ])
    #expect(day.turns == 3)
    #expect(day.prompts == 2)
    #expect(day.sessions == ["claude-desktop": 1])
  }

  @Test func workingTimeGoesToTheHourEachGapStarts() {
    let day = fold([prompt("2026-12-01T10:59:00Z"), use("2026-12-01T11:01:00Z", id: "t1", name: "Read")])
    #expect(day.workingSeconds == 120)
    #expect(day.hours[10] == 120)
    #expect(day.longestRunSeconds == 120)
  }

  @Test func longestRunSkipsTurnsWithAnAnswerOrLongGap() {
    let day = fold([
      prompt("2026-12-01T10:00:00Z"),
      use("2026-12-01T10:10:00Z", id: "t1", name: "Bash", input: ["command": "rm x"]),
      result("2026-12-01T10:20:00Z", id: "t1", extra: ["permissionDecision": ["decision": "accept", "source": "user_temporary"]]),
      prompt("2026-12-01T11:00:00Z"),
      use("2026-12-01T11:01:00Z", id: "t2", name: "Read")
    ])
    #expect(day.turnSeconds == [600, 60])
    #expect(day.longestRunSeconds == 60)
  }

  @Test func linesFromEditsBashEditsAndCreatedFiles() {
    let day = fold([
      prompt("2026-12-01T10:00:00Z"),
      result("2026-12-01T10:00:01Z", id: "a", extra: ["toolUseResult": ["filePath": "/p/a", "structuredPatch": [["lines": [" x", "-y", "+z", "+w"]]]]]),
      result("2026-12-01T10:00:02Z", id: "b", extra: ["toolUseResult": ["type": "create", "filePath": "/p/b", "content": "one\ntwo\n", "structuredPatch": []]]),
      result("2026-12-01T10:00:03Z", id: "c", extra: ["toolUseResult": ["bashEditDiff": ["files": [["filePath": "/p/c", "hunks": [["lines": ["-q"]]]]]]]])
    ])
    #expect(day.linesAdded == 4)
    #expect(day.linesRemoved == 2)
    #expect(day.files == ["/p/a", "/p/b", "/p/c"])
  }

  @Test func gitCommandsCountOnlyWhenTheyWork() {
    let day = fold([
      prompt("2026-12-01T10:00:00Z"),
      use("2026-12-01T10:00:01Z", id: "c1", name: "Bash", input: ["command": "git add x && git commit -m 'x' && git push"]),
      result("2026-12-01T10:00:02Z", id: "c1"),
      use("2026-12-01T10:00:03Z", id: "c2", name: "Bash", input: ["command": "git commit -m y"]),
      result("2026-12-01T10:00:04Z", id: "c2", isError: true),
      use("2026-12-01T10:00:05Z", id: "c3", name: "Bash", input: ["command": "gh pr create --fill"]),
      result("2026-12-01T10:00:06Z", id: "c3")
    ])
    #expect(day.commits == 1)
    #expect(day.pushes == 1)
    #expect(day.pullRequests == 1)
    #expect(day.tools["Bash"] == DayStats.ToolCounts(calls: 3, failures: 1, asked: 0))
  }

  @Test func otherRowShapes() {
    let day = fold([
      prompt("2026-12-01T10:00:00Z"),
      ["type": "system", "subtype": "compact_boundary", "timestamp": "2026-12-01T10:00:01Z"],
      ["type": "system", "subtype": "api_error", "timestamp": "2026-12-01T10:00:02Z", "retryAttempt": 1],
      ["type": "assistant", "timestamp": "2026-12-01T10:00:03Z", "isApiErrorMessage": true, "message": ["id": "e1", "model": "<synthetic>", "content": []]],
      ["type": "user", "timestamp": "2026-12-01T10:00:04Z", "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user for tool use]"]]]],
      ["type": "user", "timestamp": "2026-12-01T10:00:05Z", "permissionDecision": ["decision": "reject", "source": "user_reject"], "message": ["role": "user", "content": []]],
      ["type": "user", "timestamp": "2026-12-01T10:00:06Z", "permissionDecision": ["decision": "reject", "source": "config"], "message": ["role": "user", "content": []]],
      use("2026-12-01T10:00:07Z", id: "s1", name: "Skill", input: ["skill": "deslop"]),
      use("2026-12-01T10:00:08Z", id: "a1", name: "Agent", input: ["subagent_type": "Explore"]),
      use("2026-12-01T10:00:09Z", id: "a2", name: "Task"),
      ["type": "assistant", "timestamp": "2026-12-01T10:00:10Z", "effort": "high", "message": ["id": "m9", "model": "claude-fable-5-2", "content": [], "usage": ["output_tokens": 100, "output_tokens_details": ["thinking_tokens": 40], "speed": "fast"]]],
      ["type": "assistant", "timestamp": "2026-12-01T10:00:11Z", "effort": "high", "message": ["id": "m9", "model": "claude-fable-5-2", "content": [], "usage": ["output_tokens": 100, "speed": "fast"]]]
    ])
    #expect(day.compactions == 1)
    #expect(day.apiErrors == 1)
    #expect(day.interruptions == 1)
    #expect(day.rejections == 1)
    #expect(day.skills == ["deslop": 1])
    #expect(day.agentTypes == ["Explore": 1, "": 1])
    #expect(day.efforts == ["high": 1])
    #expect(day.fastReplies == 1)
    #expect(day.timedReplies == 1)
    #expect(day.tokens["claude-fable-5-2"]?.thinking == 40)
  }

  @Test func agentFilesCountNoSessionOrTime() {
    let day = fold([prompt("2026-12-01T10:00:00Z"), use("2026-12-01T10:05:00Z", id: "t1", name: "Read")], isAgent: true)
    #expect(day.sessions.isEmpty)
    #expect(day.turns == 0)
    #expect(day.workingSeconds == 0)
    #expect(day.tools["Read"]?.calls == 1)
  }

  @Test func percentileStreakAndModelNames() {
    #expect(ReportBuilder.percentile([5, 1, 3, 2, 4, 6, 7, 8, 9, 10], 0.9) == 9)
    #expect(ReportBuilder.percentile([], 0.9) == nil)
    var active = DayStats()
    active.prompts = 1
    #expect(ReportBuilder.streak([active, DayStats(), active, active, DayStats()]) == 2)
    #expect(ReportBuilder.streak([active, active, active]) == 3)
    #expect(ReportBuilder.modelName("claude-opus-5-5") == "Opus")
  }

  @Test func reportPeriodsAndBreakdowns() {
    let today = Date(timeIntervalSince1970: 1_796_000_000)
    let keys = SnapshotBuilder.dayKeys(84, endingAt: today, calendar: calendar)
    var day = DayStats()
    day.turns = 2
    day.prompts = 1
    day.commits = 3
    day.workingSeconds = 100
    day.hours[9] = 100
    day.turnSeconds = [40, 60]
    day.tools = ["mcp__safari__click": DayStats.ToolCounts(calls: 2), "mcp__safari__find": DayStats.ToolCounts(calls: 1), "Read": DayStats.ToolCounts(calls: 5)]
    day.tokens = ["claude-opus-5-5": DayStats.Tokens(replies: 2, output: 10), "claude-opus-4-1": DayStats.Tokens(replies: 1, output: 5)]
    var other = DayStats()
    other.turns = 1
    other.commits = 1
    let report = ReportBuilder.report(["/p/one": [keys[83]: day, keys[80]: day], "/p/two": [keys[70]: other]], today: today, calendar: calendar)
    let commits = report.rows.first { $0.stat == .commits }
    #expect(commits?.values == [.today: 3, .week: 6, .month: 7])
    #expect(commits?.daily.count == 84)
    #expect(report.rows.first { $0.stat == .activeDays }?.values[.week] == 2)
    #expect(report.rows.first { $0.stat == .streak }?.values == [.today: 1])
    #expect(report.rows.first { $0.stat == .medianTurn }?.values[.today] == 50)
    #expect(report.rows.first { $0.stat == .cacheHits }?.values[.today] == nil)

    let week = report.breakdowns[.week] ?? []
    #expect(week.first { $0.kind == .projects }?.rows.map(\.name) == ["one"])
    #expect(week.first { $0.kind == .mcpServers }?.rows.first?.values == [6])
    #expect(week.first { $0.kind == .tools }?.rows.first?.name == "Read")
    #expect(week.first { $0.kind == .models }?.rows.first?.values.first == 6)
    #expect(week.first { $0.kind == .hours }?.rows[9].values == [200])
    #expect(report.breakdowns[.month]?.first { $0.kind == .projects }?.rows.count == 2)
  }
}
