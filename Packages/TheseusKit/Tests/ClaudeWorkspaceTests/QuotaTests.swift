import Foundation
import StatsSnapshot
import Testing
@testable import ClaudeWorkspace

@Suite struct QuotaTests {
  let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  func lines(_ rows: [[String: Any]]) throws -> Data {
    Data(try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }.joined().utf8)
  }

  func prompt(_ time: String, text: String = "build it") -> [String: Any] {
    ["type": "user", "timestamp": time, "turnPosition": ["promptIndex": 0, "turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": text]]
  }

  func reply(_ time: String, id: String, input: Int = 10, read: Int = 0, write5m: Int = 0, write1h: Int = 0, tool: (id: String, name: String, input: [String: Any])? = nil) -> [String: Any] {
    let content: [[String: Any]] = tool.map { [["type": "tool_use", "id": $0.id, "name": $0.name, "input": $0.input]] } ?? []
    let usage: [String: Any] = ["input_tokens": input, "output_tokens": 100, "cache_read_input_tokens": read, "cache_creation_input_tokens": write5m + write1h, "cache_creation": ["ephemeral_5m_input_tokens": write5m, "ephemeral_1h_input_tokens": write1h]]
    return ["type": "assistant", "timestamp": time, "message": ["id": id, "model": "claude-opus-5-5", "content": content, "usage": usage]]
  }

  func result(_ time: String, id: String, isError: Bool = false) -> [String: Any] {
    ["type": "user", "timestamp": time, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": isError, "content": "x"]]]]
  }

  func waste(_ state: TranscriptStats.State) -> [WasteKind: TokenCounts] {
    state.buckets.values.flatMap(\.values).reduce(into: [:]) { result, bucket in
      for (kind, tokens) in bucket.waste { result[kind, default: TokenCounts()].add(tokens) }
    }
  }

  @Test func classesEachReplyIntoOneWasteKind() throws {
    let state = TranscriptStats.fold(try lines([
      prompt("2026-12-01T10:00:00Z"),
      reply("2026-12-01T10:00:10Z", id: "m1", read: 50_000, tool: ("b1", "Bash", ["command": "xcodebuild -scheme App build"])),
      result("2026-12-01T10:00:20Z", id: "b1", isError: true),
      reply("2026-12-01T10:00:30Z", id: "m2", read: 50_000, tool: ("b2", "Bash", ["command": "ls"])),
      result("2026-12-01T10:00:40Z", id: "b2", isError: true),
      result("2026-12-01T10:00:41Z", id: "b3", isError: true),
      reply("2026-12-01T10:00:50Z", id: "m3", read: 50_000),
      prompt("2026-12-01T12:00:00Z"),
      reply("2026-12-01T12:00:10Z", id: "m4", input: 1_000, read: 1_000, write1h: 60_000),
      reply("2026-12-01T12:00:20Z", id: "m5", read: 250_000)
    ]), into: TranscriptStats.State(isAgent: false), calendar: calendar)
    let kinds = waste(state)

    // m2 follows a failed build, m3 the third failure in a row, m4 two hours idle, m5 a large context.
    #expect(kinds[.failedBuild]?.cacheRead == 50_000)
    #expect(kinds[.retryLoop]?.cacheRead == 50_000)
    #expect(kinds[.coldResume] == TokenCounts(input: 1_000, write1h: 60_000))
    #expect(kinds[.largeContext] == TokenCounts(input: 10, cacheRead: 250_000))
  }

  @Test func turnsAndSkillsCarryTheirReplies() throws {
    let fold = TranscriptStats.fold(try lines([
      prompt("2026-12-01T10:00:00Z", text: "ship it\nnow"),
      reply("2026-12-01T10:00:10Z", id: "m1", tool: ("s1", "Skill", ["skill": "deslop"])),
      reply("2026-12-01T10:00:20Z", id: "m2", input: 5),
      prompt("2026-12-01T10:05:00Z"),
      reply("2026-12-01T10:05:10Z", id: "m3")
    ]), isAgent: false, calendar: calendar)
    #expect(fold.turns.map(\.prompt) == ["ship it", "build it"])
    #expect(fold.turns.first?.tokens["claude-opus-5-5"]?.output == 200)
    let skills = fold.buckets.values.flatMap(\.values).compactMap { $0.skills["deslop"] }
    #expect(skills.map(\.input) == [5])
  }

  @Test func weightsFollowEachModelsPrices() throws {
    let tokens = TokenCounts(input: 100, output: 10, cacheRead: 1_000, write5m: 100, write1h: 100)
    #expect(tokens.weighted(model: "claude-opus-5-5") == 100 + 50 + 50 + 125 + 200)
    #expect(tokens.weighted(model: "claude-fable-5-2") == 100 + 50 + 25 + 125 + 200)
  }

  /// A week of readings where each point costs one million weighted Opus tokens, plus one rise with nothing spent here.
  func history(points: Int, start: Date) -> (lines: [UsageHistory.Line], sources: [QuotaSource]) {
    let resets = start.addingTimeInterval(7 * 86400)
    var lines: [UsageHistory.Line] = []
    var buckets: [Int: [String: Bucket]] = [:]

    for point in 0...points {
      let at = start.addingTimeInterval(Double(point) * 3600)
      lines.append(UsageHistory.Line(at: at, kind: "weekly_all", percent: Double(point), resetsAt: resets))

      guard point < points else { continue }

      // Spent between this reading and the next; the fortieth hour's rise has no local tokens.
      if point != 40 { buckets[Bucket.start(at.addingTimeInterval(600)), default: [:]]["claude-opus-5-5"] = Bucket(tokens: TokenCounts(input: 1_000_000), replies: 1, workingSeconds: 1800) }
    }

    return (lines, [QuotaSource(project: "/p/app", sessionId: "s1", agentType: nil, buckets: buckets, turns: [])])
  }

  @Test func fitsTheRateOnceThereAreEnoughIntervals() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let (lines, sources) = history(points: 50, start: start)
    let report = QuotaBuilder.report(sources, lines: lines, now: start.addingTimeInterval(50 * 3600 + 60), calendar: calendar)

    #expect(report.rate.intervals == 49)
    #expect(report.rate.isReady)
    #expect(abs((report.rate.coefficients[.opus] ?? 0) - 1) < 0.001)
    #expect(report.intervals.filter(\.isOffMac).count == 1)
    #expect(report.periods[.month]?.offMacIdle == 1)
    #expect(abs((report.periods[.month]?.projects.first?.points ?? 0) - 49) < 0.01)
  }

  @Test func dailyTotalsIncludeLaterBucketsTodayWhilePeriodsEndAtNow() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let (lines, sources) = history(points: 50, start: start)
    let now = calendar.startOfDay(for: start.addingTimeInterval(3 * 86400)).addingTimeInterval(3600)
    let tokens = TokenCounts(input: 1_000_000)
    let bucket = ["claude-opus-5-5": Bucket(tokens: tokens, waste: [.retryLoop: tokens], skills: ["fix": tokens])]
    let added = QuotaSource(project: "/p/extra", sessionId: "s2", agentType: "review", buckets: [
      Bucket.start(now.addingTimeInterval(-1800)): bucket,
      Bucket.start(now.addingTimeInterval(1800)): bucket,
      Bucket.start(now.addingTimeInterval(-8 * 86400)): bucket
    ], turns: [])
    let report = QuotaBuilder.report(sources + [added], lines: lines, now: now, calendar: calendar)
    let today = try #require(report.periods[.today])
    let week = try #require(report.periods[.week])
    let month = try #require(report.periods[.month])

    #expect(report.dailyPoints.count == 28)
    #expect(report.dailyPoints.last?.points[.opus] == 2)
    #expect(report.dailyWaste.last?.points[.retryLoop] == 2)
    #expect(today.waste[.retryLoop] == 1)
    #expect(week.waste[.retryLoop] == 1)
    #expect(month.waste[.retryLoop] == 2)
    #expect(today.skills.first?.points == 1)
    #expect(today.agentTypes.first?.points == 1)
  }

  @Test func notReadyBelowTheIntervalCount() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let (lines, sources) = history(points: 10, start: start)
    let report = QuotaBuilder.report(sources, lines: lines, now: start.addingTimeInterval(11 * 3600), calendar: calendar)

    #expect(!report.rate.isReady)
    #expect(report.periods[.week]?.projects.isEmpty == true)
    #expect(report.dailyPoints.isEmpty)
  }

  @Test func burnProjectsTheCurrentPace() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [UsageHistory.Line(at: start.addingTimeInterval(24 * 3600), kind: "weekly_all", percent: 20, resetsAt: resets)]
    let report = QuotaBuilder.report([], lines: lines, now: start.addingTimeInterval(25 * 3600), calendar: calendar)
    let burn = report.burn[0]

    // 20 points over the last 24 hours, held from the reading at hour 24 to now at hour 25.
    #expect(burn.windows.first?.points.map(\.hours) == [0, 24, 25])
    #expect(burn.projection.first == BurnCurve.Point(hours: 25, percent: 20))
    #expect(burn.projection.last == BurnCurve.Point(hours: 121, percent: 100))
    #expect(burn.runsOut == start.addingTimeInterval(121 * 3600))
  }

  @Test func burnRateUsesOnlyTheLastDay() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [
      UsageHistory.Line(at: start.addingTimeInterval(2 * 3600), kind: "weekly_all", percent: 40, resetsAt: resets),
      UsageHistory.Line(at: start.addingTimeInterval(40 * 3600), kind: "weekly_all", percent: 46, resetsAt: resets)
    ]
    let burn = QuotaBuilder.report([], lines: lines, now: start.addingTimeInterval(48 * 3600), calendar: calendar).burn[0]

    // 6 points in the last 24 hours lasts past the reset, though 46 points in 48 hours would not.
    #expect(burn.runsOut == nil)
    #expect(burn.projection.last == BurnCurve.Point(hours: 168, percent: 76))
  }

  @Test func idleDayProjectsFlat() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [UsageHistory.Line(at: start.addingTimeInterval(3600), kind: "weekly_all", percent: 30, resetsAt: resets)]
    let burn = QuotaBuilder.report([], lines: lines, now: start.addingTimeInterval(60 * 3600), calendar: calendar).burn[0]

    #expect(burn.runsOut == nil)
    #expect(burn.projection.last == BurnCurve.Point(hours: 168, percent: 30))
  }

  @Test func resetsASecondApartAreOneWindow() throws {
    let resets = Date(timeIntervalSince1970: 1_797_604_800)
    let lines = [
      UsageHistory.Line(at: resets.addingTimeInterval(-100 * 3600), kind: "weekly_all", percent: 10, resetsAt: resets),
      UsageHistory.Line(at: resets.addingTimeInterval(-90 * 3600), kind: "weekly_all", percent: 12, resetsAt: resets.addingTimeInterval(1))
    ]

    #expect(QuotaBuilder.group(lines).map(\.lines.count) == [2])
  }

  @Test func widgetSnapshotPicksWeeklyFableAndSession() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [
      UsageHistory.Line(at: start.addingTimeInterval(3600), kind: "session", percent: 10, resetsAt: start.addingTimeInterval(5 * 3600)),
      UsageHistory.Line(at: start.addingTimeInterval(3600), kind: "weekly_all", percent: 5, resetsAt: resets),
      UsageHistory.Line(at: start.addingTimeInterval(3600), kind: "weekly_scoped", scope: "Fable", percent: 2, resetsAt: resets)
    ]
    let snapshot = StatsSnapshot(history: lines, largeContexts: [], now: start.addingTimeInterval(2 * 3600))

    #expect(snapshot.weekly?.limit == .weekly)
    #expect(snapshot.weekly?.percent == 5)
    #expect(snapshot.fable?.limit == LimitID(kind: "weekly_scoped", scope: "Fable"))
    #expect(snapshot.session?.hours == 5)
    #expect(snapshot.session?.percent == 10)
    #expect(StatsSnapshot(history: [lines[0]], largeContexts: [], now: start).weekly == nil)
    #expect(StatsSnapshot(history: [lines[0]], largeContexts: [], now: start).fable == nil)
  }

  @Test func weeksCountLockoutAndFullSessions() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let sessionEnd = start.addingTimeInterval(10 * 3600)
    let lines = [
      UsageHistory.Line(at: start.addingTimeInterval(8 * 3600), kind: "session", percent: 100, resetsAt: sessionEnd),
      UsageHistory.Line(at: resets.addingTimeInterval(-10 * 3600), kind: "weekly_all", percent: 100, resetsAt: resets)
    ]
    let report = QuotaBuilder.report([], lines: lines, now: resets.addingTimeInterval(3600), calendar: calendar)

    #expect(report.weeks == [WeekWindow(resets: resets, finalPercent: 100, isCurrent: false, lockoutHours: 10, fullSessions: 1)])
    #expect(report.sessions.first?.finalPercent == 100)
  }
}
