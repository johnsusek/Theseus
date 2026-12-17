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
}
