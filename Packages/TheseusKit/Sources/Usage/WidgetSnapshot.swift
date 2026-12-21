import Foundation
import StatsSnapshot

extension StatsSnapshot {
  /// The widgets' burn curves from the usage history, with the large contexts found apart.
  public init(history lines: [UsageHistory.Line], largeContexts: [LargeContext], now: Date = .now) {
    let windows = QuotaBuilder.group(lines)
    let fable = windows.last { window in
      let scope = window.limit.scope?.lowercased() ?? ""
      return window.limit.kind == "weekly_scoped" && (scope.contains("fable") || scope.contains("mythos"))
    }?.limit
    let curve = { (limit: LimitID) -> BurnCurve? in
      let own = windows.filter { $0.limit == limit }
      guard !own.isEmpty else { return nil }

      var curve = QuotaBuilder.burn(own, limit: limit, now: now)
      curve.credits = QuotaBuilder.credits(lines, windows: own, now: now)
      return curve
    }
    self.init(writtenAt: now, weekly: curve(.weekly), fable: fable.flatMap(curve), session: curve(.session), largeContexts: largeContexts)
  }

  /// The credits paying for `limit` since its current window filled, for the plan usage popover.
  public static func credits(history lines: [UsageHistory.Line], limit: LimitID, now: Date = .now) -> CreditsBurn? {
    QuotaBuilder.credits(lines, windows: QuotaBuilder.group(lines).filter { $0.limit == limit }, now: now)
  }
}
