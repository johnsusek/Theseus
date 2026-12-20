import Foundation
import StatsSnapshot
import Testing
@testable import ClaudeWorkspace

@Suite struct QuotaTests {
  func weeklyBurn(_ lines: [UsageHistory.Line], now: Date) -> BurnCurve { QuotaBuilder.burn(QuotaBuilder.group(lines), limit: .weekly, now: now) }

  /// A reading at the window's start and one each hour after, rising `rate` points an hour.
  func steady(_ rate: Double, from start: Date, hours: Int) -> [UsageHistory.Line] {
    (0...hours).map { hour in UsageHistory.Line(at: start.addingTimeInterval(Double(hour) * 3600), kind: "weekly_all", percent: rate * Double(hour), resetsAt: start.addingTimeInterval(7 * 86400)) }
  }

  /// Three days of 10 points each, spent from hour 9 to 17 of the day: under two completed weeks the hours of the day repeat, so the
  /// night ahead stays nearly flat and the forecast reaches about 70% at the reset.
  @Test func burnFollowsTheHoursOfTheDay() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(7 * 86400)
    let days = (0..<3).flatMap { (day: Int) -> [UsageHistory.Line] in
      (9..<17).map { (hour: Int) -> UsageHistory.Line in
        let percent = Double(day) * 10 + Double(hour - 8) * 1.25
        return UsageHistory.Line(at: start.addingTimeInterval(Double(day * 24 + hour + 1) * 3600), kind: "weekly_all", percent: percent, resetsAt: resets)
      }
    }
    let burn = weeklyBurn([UsageHistory.Line(at: start, kind: "weekly_all", percent: 0, resetsAt: resets)] + days, now: start.addingTimeInterval(72 * 3600))
    let night = try #require(burn.projection.first { $0.hours == 81 })

    #expect(burn.projection.first == BurnCurve.Point(hours: 72, percent: 30))
    #expect(night.percent < 31.5)
    #expect(burn.runsOut == nil)
    #expect(burn.projection.last.map { $0.hours == 168 && (65...75).contains($0.percent) } == true)
    #expect(burn.band.isEmpty)
  }

  /// Weeks spending 0.5 and 0.25 points an hour, then 12 points in this week's first day: the band runs from where the slower
  /// week's shape at this pace lands (12 + 0.25 * 17/11 * 144) to the faster one's (12 + 0.5 * 144).
  @Test func bandSpansTheEarlierWeeks() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let week: TimeInterval = 7 * 86400
    let lines = steady(0.5, from: start, hours: 168) + steady(0.25, from: start.addingTimeInterval(week), hours: 168) + steady(0.5, from: start.addingTimeInterval(2 * week), hours: 24)
    let burn = weeklyBurn(lines, now: start.addingTimeInterval(2 * week + 24 * 3600))
    let end = try #require(burn.band.last)

    #expect(end.hours == 168)
    #expect(abs(end.low - (12 + 0.25 * 17 / 11 * 144)) < 0.01)
    #expect(abs(end.high - 84) < 0.01)
    #expect(burn.band.first == BurnCurve.Range(hours: 24, low: 12, high: 12))
  }

  /// A 30-point burst at the session's start counts for less than the quiet two hours since, so the forecast lasts to the reset,
  /// where the session's average of 12.8 points an hour would not.
  @Test func sessionWeighsRecentStretches() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let resets = start.addingTimeInterval(5 * 3600)
    let lines = [
      UsageHistory.Line(at: start.addingTimeInterval(900), kind: "session", percent: 30, resetsAt: resets),
      UsageHistory.Line(at: start.addingTimeInterval(7200), kind: "session", percent: 32, resetsAt: resets)
    ]
    let burn = QuotaBuilder.burn(QuotaBuilder.group(lines), limit: .session, now: start.addingTimeInterval(9000))

    #expect(burn.runsOut == nil)
    #expect(burn.projection.last.map { $0.hours == 5 && (40...55).contains($0.percent) } == true)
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

  /// The weekly limit fills at hour 100 with 2 credits spent; 8 more in the 4 hours since leave 90 of 100, which run out before the
  /// reset at 168.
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
    let runsOut = try #require(burn.runsOut)
    #expect(runsOut > start.addingTimeInterval(104 * 3600) && runsOut < resets)
    let end = try #require(burn.projection.last)
    #expect(end.credits == 0 && abs(end.hours - runsOut.timeIntervalSince(burn.filledAt) / 3600) < 0.001)
    #expect(snapshot.session == nil)
  }

  @Test func creditsAbsentUntilTheLimitFills() throws {
    let start = Date(timeIntervalSince1970: 1_797_000_000)
    let lines = [UsageHistory.Line(at: start, kind: "weekly_all", percent: 99, resetsAt: start.addingTimeInterval(86400)), credits(0.5, spent: 2, cap: 100, from: start)]

    #expect(StatsSnapshot(history: lines, largeContexts: [], now: start.addingTimeInterval(3600)).weekly?.credits == nil)
  }

  /// Raising the cap from 10 to 500 steps the credits left up, and the spend counts only what was spent: 4 credits since the fill,
  /// which with no history to shape it is spread as if over at least three hours, so the 8 hours to the reset take 4 / 3 * 8.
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
    #expect(abs(burn.atReset - (493 - 4.0 / 3 * 8)) < 0.0001)
  }
}
