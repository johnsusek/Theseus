import AppKit
import ClaudeEngine
import Foundation
import StatsSnapshot
import Testing
@testable import TheseusUI

struct PlanMeterTests {
  private let fiveHour = #"{"kind": "session", "group": "session", "percent": 76, "severity": "warning"}"#
  private let weekly = #"{"kind": "weekly", "group": "weekly", "percent": 29, "severity": "normal"}"#
  private let fable = #"{"kind": "weekly_scoped", "group": "weekly", "percent": 90, "severity": "critical", "scope": {"model": {"display_name": "Fable"}}}"#

  private let full = #"{"kind": "weekly_all", "group": "weekly", "percent": 100, "severity": "critical"}"#

  private func usage(_ limits: [String], available: Bool = true, credits: String = "") throws -> PlanUsage {
    let json = #"{"session": {"total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0}, "subscription_type": "max", "rate_limits_available": \#(available), "rate_limits": {\#(credits)"limits": [\#(limits.joined(separator: ","))]}}"#
    return try JSONDecoder().decode(PlanUsage.self, from: Data(json.utf8))
  }

  /// 10.74 of 500 credits spent, as the CLI reported on 2026-12-19.
  private func credits(enabled: Bool = true, capReached: Bool = false, spent: Int = 1074) -> String {
    #""extra_usage": {"is_enabled": \#(enabled), "spend_limit_reached": \#(capReached)}, "spend": {"enabled": \#(enabled), "severity": "normal", "spent": {"money": null, "credits": {"amount_minor": \#(spent), "exponent": 2}}, "cap": {"money": null, "credits": {"amount_minor": 50000, "exponent": 2}}}, "#
  }

  @Test func creditsPayOnlyWhileALimitIsFull() throws {
    #expect(PlanMeter(try usage([fiveHour, full], credits: credits()), balance: nil, model: nil).isOnCredits)
    #expect(!PlanMeter(try usage([fiveHour, weekly], credits: credits()), balance: nil, model: nil).isOnCredits)
    #expect(!PlanMeter(try usage([fiveHour, full], credits: credits(enabled: false)), balance: nil, model: nil).isOnCredits)
    #expect(!PlanMeter(try usage([fiveHour, full], credits: credits(capReached: true)), balance: nil, model: nil).isOnCredits)
    #expect(!PlanMeter(try usage([fiveHour, full]), balance: nil, model: nil).isOnCredits)
  }

  /// 89.26 credits bought and 489.26 of the cap unspent: the balance is what is left, and the bar is its share of the month's 100.
  @Test func creditsRowLeadsWhileCreditsPay() throws {
    let meter = PlanMeter(try usage([fiveHour, full], credits: credits()), balance: 89.26, model: nil)
    let rows = meter.rows()

    #expect(rows.map(\.title) == ["Credits", "5-hour limit", "Weekly · all models"])
    #expect(rows[0].value == "89 left")
    #expect(rows[0].detail == "10.74 of 500 used")
    #expect(abs((rows[0].fraction ?? 0) - 89.26 / 100) < 0.0001)
    #expect(meter.summary == "89 credits left, 5-hour limit 76%, Weekly · all models 100%")
    #expect(PlanMeter(try usage([fiveHour, weekly], credits: credits()), balance: 89.26, model: nil).rows().map(\.title) == ["5-hour limit", "Weekly · all models"])
  }

  /// The cap decides when it is nearer than the balance, and an unread balance says so instead of guessing.
  @Test func creditsLeftTakesTheNearerOfBalanceAndCap() throws {
    #expect(PlanMeter(try usage([fiveHour, full], credits: credits(spent: 49000)), balance: 89.26, model: nil).creditsLeft == 10)
    let unknown = PlanMeter(try usage([fiveHour, full], credits: credits()), balance: nil, model: nil)
    #expect(unknown.creditsLeft == nil)
    #expect(unknown.rows().first?.value == "Balance unknown")
    #expect(unknown.summary == "5-hour limit 76%, Weekly · all models 100%")
  }

  @Test func creditsPaceReadsTheForecast() throws {
    let meter = PlanMeter(try usage([fiveHour, full], credits: credits()), balance: 89.26, model: nil)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let lasting = CreditsBurn(filledAt: now, resets: now.addingTimeInterval(86400), points: [], projection: [CreditsBurn.Point(hours: 24, credits: 401.6)], runsOut: nil)
    let short = CreditsBurn(filledAt: now, resets: now.addingTimeInterval(86400), points: [], projection: [], runsOut: now.addingTimeInterval(3600))

    #expect(meter.rows(now: now, burn: lasting).first?.pace == "On pace for 401 left at reset")
    #expect(meter.rows(now: now, burn: short).first?.pace?.hasPrefix("On pace to run out") == true)
  }

  /// The dashed ring counts down: 489 left after 10.74 spent fills nearly all of it, and the center holds the count.
  @MainActor @Test func gaugeDrawsCreditsLeft() throws {
    let meter = PlanMeter(try usage([fiveHour, full], credits: credits()), balance: 489, model: nil)
    let low = PlanMeter(try usage([fiveHour, full], credits: credits(spent: 40000)), balance: 5, model: nil)
    let side = 28.0
    let scale = 4.0
    let pixels = Int(side * scale)
    let draw = { (meter: PlanMeter) throws -> NSBitmapImageRep in
      let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      planGauge(meter, side: side, label: "", colored: true).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
      NSGraphicsContext.restoreGraphicsState()
      return rep
    }
    let opaque = { (rep: NSBitmapImageRep) in (0..<pixels).reduce(0) { total, column in total + (0..<pixels).filter { (rep.colorAt(x: column, y: $0)?.alphaComponent ?? 0) > 0.5 }.count } }
    let center = { (rep: NSBitmapImageRep) in (pixels / 2 - 8..<pixels / 2 + 8).contains { column in (pixels / 2 - 8..<pixels / 2 + 8).contains { (rep.colorAt(x: column, y: $0)?.alphaComponent ?? 0) > 0.5 } } }

    let mostlyLeft = try draw(meter)
    let mostlySpent = try draw(low)
    #expect(center(mostlyLeft))
    #expect(opaque(mostlyLeft) > opaque(mostlySpent))
  }

  @Test func modelScopedLimitShowsOnlyForThatModel() throws {
    let usage = try usage([fiveHour, weekly, fable])
    let opus = PlanMeter(usage, balance: nil, model: "claude-opus-5-5")
    let fableMeter = PlanMeter(usage, balance: nil, model: "claude-fable-5-2")

    #expect(opus.rows().map(\.title) == ["5-hour limit", "Weekly · all models"])
    #expect(fableMeter.rows().map(\.title) == ["5-hour limit", "Weekly · all models", "Weekly · Fable"])
  }

  @Test func gaugePartsPickTheirLimits() throws {
    let usage = try usage([fable, weekly, fiveHour])
    let fableMeter = PlanMeter(usage, balance: nil, model: "claude-fable-5-2")
    let opus = PlanMeter(usage, balance: nil, model: "claude-opus-5-5")

    #expect(fableMeter.session?.percent == 76)
    #expect(fableMeter.weekly?.percent == 29)
    #expect(fableMeter.scoped?.percent == 90)
    #expect(opus.weekly?.percent == 29)
    #expect(opus.scoped == nil)
  }

  /// Alpha only, since the accent color follows the system setting. The pie runs to 76%, and the ring shows the fuller of the weekly (29%) and Fable (50%) limits.
  @MainActor @Test func gaugeDrawsPieAndFullerWeeklyRing() throws {
    let half = #"{"kind": "weekly_scoped", "group": "weekly", "percent": 50, "severity": "normal", "scope": {"model": {"display_name": "Fable"}}}"#
    let meter = PlanMeter(try usage([fiveHour, weekly, half]), balance: nil, model: "claude-fable-5-2")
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
    let session = PlanMeter(try usage([spent, weekly]), balance: nil, model: nil)
    let overMeter = PlanMeter(try usage([fiveHour, over]), balance: nil, model: nil)

    #expect(session.isFull)
    #expect(session.summary == "5-hour limit 100%, Weekly · all models 29%")
    #expect(session.rows().map(\.value) == ["100%", "29%"])
    #expect(overMeter.isFull)
    #expect(overMeter.rows().map(\.value) == ["76%", "104%"])
    #expect(PlanMeter(try usage([fiveHour, rounding]), balance: nil, model: nil).isFull)
    #expect(!PlanMeter(try usage([fiveHour, close]), balance: nil, model: nil).isFull)
    #expect(!PlanMeter(try usage([fiveHour, weekly]), balance: nil, model: "claude-opus-5-5").isFull)
  }

  @Test func headerNamesThePlan() throws {
    #expect(PlanMeter(try usage([weekly]), plan: "Claude Ultra", balance: nil, model: nil).header == "Plan usage limits · Claude Ultra")
  }

  @Test func resetTimeTodayReadsAt() throws {
    let now = try Date("2026-11-30T12:00:00Z", strategy: .iso8601)
    let limit = #"{"kind": "session", "group": "session", "percent": 10, "severity": "normal", "resets_at": "2026-11-30T15:00:00Z"}"#
    let time = try Date("2026-11-30T15:00:00Z", strategy: .iso8601).formatted(date: .omitted, time: .shortened)

    #expect(PlanMeter(try usage([limit]), balance: nil, model: nil).rows(now: now).first?.detail == "Resets at \(time)")
  }

  @Test func accountWithoutLimitsShowsNothing() throws {
    let meter = PlanMeter(try usage([fiveHour], available: false), balance: nil, model: nil)

    #expect(meter.limits.isEmpty)
    #expect(meter.summary == nil)
  }
}
