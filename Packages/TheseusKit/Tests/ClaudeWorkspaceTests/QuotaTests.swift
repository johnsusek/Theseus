import Foundation
import StatsSnapshot
import Testing
@testable import ClaudeWorkspace

@Suite struct QuotaTests {
  func weeklyBurn(_ lines: [UsageHistory.Line], now: Date) -> BurnCurve { QuotaBuilder.burn(QuotaBuilder.group(lines), limit: .weekly, now: now) }

  @Test func burnProjectsTheCurrentPace() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [UsageHistory.Line(at: start.addingTimeInterval(24 * 3600), kind: "weekly_all", percent: 20, resetsAt: resets)]
    let burn = weeklyBurn(lines, now: start.addingTimeInterval(25 * 3600))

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
    let burn = weeklyBurn(lines, now: start.addingTimeInterval(48 * 3600))

    // 6 points in the last 24 hours lasts past the reset, though 46 points in 48 hours would not.
    #expect(burn.runsOut == nil)
    #expect(burn.projection.last == BurnCurve.Point(hours: 168, percent: 76))
  }

  @Test func idleDayProjectsFlat() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [UsageHistory.Line(at: start.addingTimeInterval(3600), kind: "weekly_all", percent: 30, resetsAt: resets)]
    let burn = weeklyBurn(lines, now: start.addingTimeInterval(60 * 3600))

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

  /// A balance well above the cap unless given, so the cap decides what is left.
  func credits(_ hours: Double, spent: Double, cap: Double, balance: Double = 10_000, from start: Date) -> UsageHistory.Line {
    UsageHistory.Line(at: start.addingTimeInterval(hours * 3600), kind: "credits", percent: spent / cap * 100, spent: spent, cap: cap, balance: balance)
  }

  /// With 81 credits bought and 485 of a 500 cap unspent, the balance decides: the curve counts down from it, and a reading without a
  /// balance is left out.
  @Test func balanceBelowTheCapDecides() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let lines = [
      UsageHistory.Line(at: start, kind: "weekly_all", percent: 100, resetsAt: start.addingTimeInterval(10 * 3600)),
      credits(0, spent: 15, cap: 500, balance: 85, from: start),
      UsageHistory.Line(at: start.addingTimeInterval(1800), kind: "credits", percent: 3, spent: 17, cap: 500),
      credits(1, spent: 19, cap: 500, balance: 81, from: start)
    ]
    let burn = try #require(StatsSnapshot.credits(history: lines, limit: .weekly, now: start.addingTimeInterval(3600)))

    #expect(burn.points.map(\.credits) == [85, 81, 81])
    #expect(burn.remaining == 81)
  }

  /// The weekly limit fills at hour 100 with 2 credits spent; 8 more in the 4 hours since leave 90 of 100, at 2 an hour, which runs
  /// out at hour 149, before the reset at 168.
  @Test func creditsCountDownFromTheFill() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let lines = [
      UsageHistory.Line(at: start.addingTimeInterval(90 * 3600), kind: "weekly_all", percent: 95, resetsAt: resets),
      credits(95, spent: 2, cap: 100, from: start),
      UsageHistory.Line(at: start.addingTimeInterval(100 * 3600), kind: "weekly_all", percent: 100, resetsAt: resets),
      credits(102, spent: 6, cap: 100, from: start),
      credits(104, spent: 10, cap: 100, from: start)
    ]
    let snapshot = StatsSnapshot(history: lines, largeContexts: [], now: start.addingTimeInterval(104 * 3600))
    let burn = try #require(snapshot.weekly?.credits)

    #expect(burn.filledAt == start.addingTimeInterval(100 * 3600))
    #expect(burn.points.map(\.credits) == [98, 94, 90, 90])
    #expect(burn.remaining == 90)
    #expect(burn.runsOut == start.addingTimeInterval(149 * 3600))
    #expect(burn.projection.last == CreditsBurn.Point(hours: 49, credits: 0))
    #expect(snapshot.session == nil)
  }

  @Test func creditsAbsentUntilTheLimitFills() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let lines = [UsageHistory.Line(at: start, kind: "weekly_all", percent: 99, resetsAt: start.addingTimeInterval(86400)), credits(0.5, spent: 2, cap: 100, from: start)]

    #expect(StatsSnapshot(history: lines, largeContexts: [], now: start.addingTimeInterval(3600)).weekly?.credits == nil)
  }

  /// Raising the cap from 10 to 500 steps the credits left up, and the rate counts only what was spent: 4 credits in 2 hours.
  @Test func raisedCapStepsUpAndKeepsTheRate() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(10 * 3600)
    let lines = [
      UsageHistory.Line(at: start, kind: "weekly_all", percent: 100, resetsAt: resets),
      credits(0, spent: 3, cap: 10, from: start),
      credits(1, spent: 5, cap: 10, from: start),
      credits(2, spent: 7, cap: 500, from: start)
    ]
    let burn = try #require(StatsSnapshot.credits(history: lines, limit: .weekly, now: start.addingTimeInterval(2 * 3600)))

    #expect(burn.points.map(\.credits) == [7, 5, 493, 493])
    #expect(burn.runsOut == nil)
    #expect(burn.atReset == 477)
  }
}
