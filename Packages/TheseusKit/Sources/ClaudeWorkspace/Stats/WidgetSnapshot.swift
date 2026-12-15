import Foundation
import StatsSnapshot

extension StatsSnapshot {
  /// The widgets' burn curves from the usage history alone, built the same way as the Stats window's.
  public init(history lines: [UsageHistory.Line], now: Date = .now) {
    let windows = QuotaBuilder.group(lines)
    let fable = windows.last { $0.limit.kind == "weekly_scoped" && ModelFamily(model: $0.limit.scope?.lowercased() ?? "") == .fable }?.limit
    let curve = { (limit: LimitID) in QuotaBuilder.burn(windows.filter { $0.limit == limit }, limit: limit, now: now) }
    self.init(writtenAt: now, weekly: windows.contains { $0.limit == .weekly } ? curve(.weekly) : nil, fable: fable.map(curve))
  }
}
