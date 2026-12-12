import AppKit
import ClaudeEngine
import Foundation
import Testing
@testable import TheseusUI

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
    #expect(fableMeter.rows().map(\.title) == ["5-hour limit", "Weekly · all models", "Weekly · Fable"])
  }

  @Test func gaugePartsPickTheirLimits() throws {
    let usage = try usage([fable, weekly, fiveHour])
    let fableMeter = PlanMeter(usage, model: "claude-fable-5-2")
    let opus = PlanMeter(usage, model: "claude-opus-5-5")

    #expect(fableMeter.session?.percent == 76)
    #expect(fableMeter.weekly?.percent == 29)
    #expect(fableMeter.scoped?.percent == 90)
    #expect(opus.weekly?.percent == 29)
    #expect(opus.scoped == nil)
  }

  /// Alpha only, since the accent color follows the system setting. The pie runs to 76%, and the ring shows the fuller of the weekly (29%) and Fable (50%) limits.
  @MainActor @Test func gaugeDrawsPieAndFullerWeeklyRing() throws {
    let half = #"{"kind": "weekly_scoped", "group": "weekly", "percent": 50, "severity": "normal", "scope": {"model": {"display_name": "Fable"}}}"#
    let meter = PlanMeter(try usage([fiveHour, weekly, half]), model: "claude-fable-5-2")
    let side = 28.0
    let scale = 4.0
    let pixels = Int(side * scale)
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    planGauge(meter, side: side, label: "", colored: true).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    // Image points start at the bottom left, while bitmap rows run from the top.
    let alpha = { (horizontal: Double, vertical: Double) in rep.colorAt(x: Int(horizontal * scale), y: Int((side - vertical) * scale))?.alphaComponent ?? -1 }
    let center = side / 2
    let ring = center - 4 - 3.0 / 2

    #expect(abs(alpha(center + 3, center) - 0.5) < 0.05)
    #expect(alpha(center + ring * cos(-54 * .pi / 180), center + ring * sin(-54 * .pi / 180)) > 0.8)
    #expect(alpha(center - ring, center) < 0.8)
  }

  /// Weekly at 29% three and a half days in ends near 58%; the 5-hour limit at 76% two hours in runs out before its reset.
  @Test func paceProjectsTheRateToTheReset() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let usage = try usage([fiveHour, weekly])
    let session = try #require(usage.limits.first { $0.group == "session" })
    let week = try #require(usage.limits.first { $0.group == "weekly" })

    #expect(PlanMeter.projection(week, resets: now.addingTimeInterval(3.5 * 86400), now: now)?.percent == 58)
    #expect(PlanMeter.projection(week, resets: now.addingTimeInterval(3.5 * 86400), now: now)?.runsOut == nil)
    #expect(PlanMeter.projection(session, resets: now.addingTimeInterval(3 * 3600), now: now)?.runsOut != nil)
    #expect(PlanMeter.projection(week, resets: now.addingTimeInterval(6.5 * 86400), now: now) == nil)
    #expect(PlanMeter.pace(week, resets: now.addingTimeInterval(3.5 * 86400), now: now) == "On pace for 58% at reset")
    #expect(PlanMeter.pace(session, resets: now.addingTimeInterval(3 * 3600), now: now)?.hasPrefix("On pace to run out") == true)
  }

  @Test func usedUpLimitIsFull() throws {
    let spent = #"{"kind": "session", "group": "session", "percent": 100, "severity": "critical"}"#
    let over = #"{"kind": "weekly", "group": "weekly", "percent": 104, "severity": "critical"}"#
    let rounding = #"{"kind": "weekly", "group": "weekly", "percent": 99.6, "severity": "critical"}"#
    let close = #"{"kind": "weekly", "group": "weekly", "percent": 99.4, "severity": "critical"}"#
    let session = PlanMeter(try usage([spent, weekly]), model: nil)
    let overMeter = PlanMeter(try usage([fiveHour, over]), model: nil)

    #expect(session.isFull)
    #expect(session.summary == "5-hour limit 100%, Weekly · all models 29%")
    #expect(session.rows().map(\.value) == ["100%", "29%"])
    #expect(overMeter.isFull)
    #expect(overMeter.rows().map(\.value) == ["76%", "104%"])
    #expect(PlanMeter(try usage([fiveHour, rounding]), model: nil).isFull)
    #expect(!PlanMeter(try usage([fiveHour, close]), model: nil).isFull)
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
