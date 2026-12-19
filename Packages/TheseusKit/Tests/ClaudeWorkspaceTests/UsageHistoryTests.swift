import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@Suite struct UsageHistoryTests {
  @Test func writesCreditsOnlyWhenSpentCapOrBalanceChange() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)/usage.jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    let first = try UsageHistory.record(usage(session: 10, weekly: 100, fable: 60, credits: (291, 1000)), balance: 89.26, in: file)
    #expect(first.last?.kind == "credits")
    #expect(first.last?.spent == 2.91)
    #expect(first.last?.cap == 10)
    #expect(first.last?.balance == 89.26)
    #expect(abs((first.last?.creditsLeft ?? 0) - 7.09) < 0.0001)
    #expect(UsageHistory.read(file).last?.spent == 2.91)
    #expect(try UsageHistory.record(usage(session: 10, weekly: 100, fable: 60, credits: (291, 1000)), balance: 89.26, in: file).isEmpty)
    #expect(try UsageHistory.record(usage(session: 10, weekly: 100, fable: 60, credits: (1074, 1000)), balance: 89.26, in: file).map(\.kind) == ["credits"])
    #expect(try UsageHistory.record(usage(session: 10, weekly: 100, fable: 60, credits: (1074, 50000)), balance: 89.26, in: file).map(\.cap) == [500])
    #expect(try UsageHistory.record(usage(session: 10, weekly: 100, fable: 60, credits: (1074, 50000)), balance: 81.13, in: file).map(\.creditsLeft) == [81.13])
  }

  func usage(session: Double, weekly: Double, fable: Double, resets: String = "2026-12-13T19:00:00.025222+00:00", credits: (spent: Int, cap: Int)? = nil) throws -> PlanUsage {
    let limit = { (kind: String, group: String, percent: Double, scope: String?) -> [String: Any] in
      var limit: [String: Any] = ["kind": kind, "group": group, "percent": percent, "severity": "normal", "resets_at": resets, "is_active": true]
      if let scope { limit["scope"] = ["model": ["display_name": scope]] }
      return limit
    }
    var limits: [String: Any] = ["limits": [limit("session", "session", session, nil), limit("weekly_all", "weekly", weekly, nil), limit("weekly_scoped", "weekly", fable, "Fable")]]

    if let credits {
      limits["extra_usage"] = ["is_enabled": true, "spend_limit_reached": false]
      limits["spend"] = ["enabled": true, "severity": "normal", "spent": ["credits": ["amount_minor": credits.spent, "exponent": 2]], "cap": ["credits": ["amount_minor": credits.cap, "exponent": 2]]]
    }

    let reply: [String: Any] = [
      "session": ["total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0],
      "rate_limits_available": true,
      "rate_limits": limits,
    ]
    return try JSONDecoder().decode(PlanUsage.self, from: JSONSerialization.data(withJSONObject: reply))
  }

  @Test func writesOnlyChangedLimits() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)/usage.jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), balance: nil, in: file).count == 3)
    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), balance: nil, in: file).isEmpty)

    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60, resets: "2026-12-13T19:00:00.031+00:00"), balance: nil, in: file).isEmpty)

    let changed = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), balance: nil, in: file)
    #expect(changed.map(\.kind) == ["session"])

    let reset = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60, resets: "2026-12-20T19:00:00+00:00"), balance: nil, in: file)
    #expect(reset.count == 3)
    #expect(reset.last?.scope == "Fable")
    #expect(reset.last?.resetsAt == Date(timeIntervalSince1970: 1_797_793_200))

    let rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    #expect(rows.count == 7)
  }

  @Test func findsLatestReportForEachLimitAcrossChunks() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)/usage.jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), balance: nil, in: file)
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data((String(repeating: "?", count: 65_536) + "\n").utf8))
    try handle.close()

    let changed = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), balance: nil, in: file)
    #expect(changed.map(\.kind) == ["session"])
    #expect(try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), balance: nil, in: file).isEmpty)
  }
}
