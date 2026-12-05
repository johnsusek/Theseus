import ClaudeEngine
import Foundation
import Testing

struct PlanMeterTests {
  private let fiveHour = #"{"kind": "session", "group": "session", "percent": 76, "severity": "warning"}"#
  private let weekly = #"{"kind": "weekly", "group": "weekly", "percent": 29, "severity": "normal"}"#
  private let fable = #"{"kind": "weekly_scoped", "group": "weekly", "percent": 90, "severity": "critical", "scope": {"model": {"display_name": "Fable"}}}"#

  private func usage(_ limits: [String], available: Bool = true) throws -> PlanUsage {
    let json = #"{"session": {"total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0}, "subscription_type": "max", "rate_limits_available": \#(available), "rate_limits": {"limits": [\#(limits.joined(separator: ","))]}}"#
    return try JSONDecoder().decode(PlanUsage.self, from: Data(json.utf8))
  }

  @Test func modelScopedLimitShowsOnlyForThatModel() throws {
    let usage = try usage([fiveHour, weekly, fable])
    let opus = PlanMeter(usage, model: "claude-opus-5-5")
    let fableMeter = PlanMeter(usage, model: "claude-fable-5-2")

    #expect(opus.rows().map(\.title) == ["5-hour limit", "Weekly · all models"])
    #expect(opus.fraction == 0.76)
    #expect(opus.level == .warning)
    #expect(fableMeter.rows().map(\.title) == ["5-hour limit", "Weekly · all models", "Weekly · Fable"])
    #expect(fableMeter.fraction == 0.9)
    #expect(fableMeter.level == .critical)
  }

  @Test func weeklyPercentShowsFromSeventyFive() throws {
    let nearly = #"{"kind": "weekly", "group": "weekly", "percent": 74.6, "severity": "warning"}"#
    let hotSession = #"{"kind": "session", "group": "session", "percent": 95, "severity": "critical"}"#

    #expect(PlanMeter(try usage([hotSession, weekly]), model: nil).weeklyPercent == nil)
    #expect(PlanMeter(try usage([fiveHour, nearly]), model: nil).weeklyPercent == 75)
    #expect(PlanMeter(try usage([weekly, fable]), model: "claude-fable-5-2").weeklyPercent == 90)
    #expect(PlanMeter(try usage([weekly, fable]), model: "claude-opus-5-5").weeklyPercent == nil)
  }

  @Test func usedUpLimitIsFull() throws {
    let spent = #"{"kind": "session", "group": "session", "percent": 100, "severity": "critical"}"#
    let over = #"{"kind": "weekly", "group": "weekly", "percent": 104, "severity": "critical"}"#
    let rounding = #"{"kind": "weekly", "group": "weekly", "percent": 99.6, "severity": "critical"}"#
    let close = #"{"kind": "weekly", "group": "weekly", "percent": 99.4, "severity": "critical"}"#
    let session = PlanMeter(try usage([spent, weekly]), model: nil)
    let overMeter = PlanMeter(try usage([fiveHour, over]), model: nil)

    #expect(session.isFull)
    #expect(session.fraction == 1)
    #expect(session.level == .critical)
    #expect(session.summary == "5-hour limit 100%, Weekly · all models 29%")
    #expect(session.rows().map(\.value) == ["100%", "29%"])
    #expect(overMeter.isFull)
    #expect(overMeter.fraction == 1)
    #expect(overMeter.rows().map(\.value) == ["76%", "104%"])
    #expect(PlanMeter(try usage([fiveHour, rounding]), model: nil).isFull)
    #expect(!PlanMeter(try usage([fiveHour, close]), model: nil).isFull)
    #expect(PlanMeter(try usage([fiveHour, close]), model: nil).weeklyPercent == 99)
    #expect(!PlanMeter(try usage([fiveHour, weekly]), model: "claude-opus-5-5").isFull)
  }

  @Test func headerNamesThePlan() throws {
    #expect(PlanMeter(try usage([weekly]), model: nil).header == "Plan usage limits · Max")
  }

  @Test func resetTimeTodayReadsAt() throws {
    let now = try Date("2026-11-30T12:00:00Z", strategy: .iso8601)
    let limit = #"{"kind": "session", "group": "session", "percent": 10, "severity": "normal", "resets_at": "2026-11-30T15:00:00Z"}"#
    let time = try Date("2026-11-30T15:00:00Z", strategy: .iso8601).formatted(date: .omitted, time: .shortened)

    #expect(PlanMeter(try usage([limit]), model: nil).rows(now: now).first?.detail == "Resets at \(time)")
  }

  @Test func accountWithoutLimitsShowsNothing() throws {
    let meter = PlanMeter(try usage([fiveHour], available: false), model: nil)

    #expect(meter.limits.isEmpty)
    #expect(meter.summary == nil)
  }
}
