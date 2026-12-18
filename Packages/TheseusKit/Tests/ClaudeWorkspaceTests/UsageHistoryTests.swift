import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

@Suite struct UsageHistoryTests {
  func usage(session: Double, weekly: Double, fable: Double, resets: String = "2026-12-13T19:00:00.025222+00:00") throws -> PlanUsage {
    let limit = { (kind: String, group: String, percent: Double, scope: String?) -> [String: Any] in
      var limit: [String: Any] = ["kind": kind, "group": group, "percent": percent, "severity": "normal", "resets_at": resets, "is_active": true]
      if let scope { limit["scope"] = ["model": ["display_name": scope]] }
      return limit
    }
    let reply: [String: Any] = [
      "session": ["total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0],
      "rate_limits_available": true,
      "rate_limits": ["limits": [limit("session", "session", session, nil), limit("weekly_all", "weekly", weekly, nil), limit("weekly_scoped", "weekly", fable, "Fable")]],
    ]
    return try JSONDecoder().decode(PlanUsage.self, from: JSONSerialization.data(withJSONObject: reply))
  }

  @Test func writesOnlyChangedLimits() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)/usage.jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), in: file).count == 3)
    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), in: file).isEmpty)

    #expect(try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60, resets: "2026-12-13T19:00:00.031+00:00"), in: file).isEmpty)

    let changed = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), in: file)
    #expect(changed.map(\.kind) == ["session"])

    let reset = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60, resets: "2026-12-20T19:00:00+00:00"), in: file)
    #expect(reset.count == 3)
    #expect(reset.last?.scope == "Fable")
    #expect(reset.last?.resetsAt == Date(timeIntervalSince1970: 1_797_793_200))

    let rows = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
    #expect(rows.count == 7)
  }

  @Test func findsLatestReportForEachLimitAcrossChunks() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "usage-\(UUID().uuidString)/usage.jsonl")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }

    try UsageHistory.record(usage(session: 10, weekly: 50, fable: 60), in: file)
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data((String(repeating: "?", count: 65_536) + "\n").utf8))
    try handle.close()

    let changed = try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), in: file)
    #expect(changed.map(\.kind) == ["session"])
    #expect(try UsageHistory.record(usage(session: 12, weekly: 50, fable: 60), in: file).isEmpty)
  }
}
