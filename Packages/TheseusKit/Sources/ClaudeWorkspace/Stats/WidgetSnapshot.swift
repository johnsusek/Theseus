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
    let curve = { (limit: LimitID) in windows.contains { $0.limit == limit } ? QuotaBuilder.burn(windows.filter { $0.limit == limit }, limit: limit, now: now) : nil }
    self.init(writtenAt: now, weekly: curve(.weekly), fable: fable.flatMap(curve), session: curve(.session), largeContexts: largeContexts)
  }
}
