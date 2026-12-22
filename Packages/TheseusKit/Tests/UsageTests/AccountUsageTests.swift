import ClaudeEngine
import Foundation
import Synchronization
import Testing
@testable import Usage

@MainActor
struct AccountUsageTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: "account-usage-\(UUID().uuidString)")

  /// Plan usage with credits on when `spent` is given, in hundredths of a credit.
  func usage(percent: Double, spent: Int?) throws -> PlanUsage {
    var limits: [String: Any] = ["limits": [["kind": "session", "group": "session", "percent": percent, "severity": "normal", "resets_at": "2026-12-13T19:00:00Z", "is_active": true]]]

    if let spent {
      limits["extra_usage"] = ["is_enabled": true, "spend_limit_reached": false]
      limits["spend"] = ["enabled": true, "severity": "normal", "spent": ["credits": ["amount_minor": spent, "exponent": 2]], "cap": ["credits": ["amount_minor": 2000, "exponent": 2]]]
    }

    let reply: [String: Any] = [
      "session": ["total_cost_usd": 0, "total_api_duration_ms": 0, "total_duration_ms": 0, "total_lines_added": 0, "total_lines_removed": 0],
      "rate_limits_available": true,
      "rate_limits": limits,
    ]
    return try JSONDecoder().decode(PlanUsage.self, from: JSONSerialization.data(withJSONObject: reply))
  }

  func until(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
  }

  @Test func readsTheBalanceAtMostOnceAMinuteWhileCreditsAreOn() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let reads = Mutex(0)
    let history = directory.appending(path: "usage.jsonl")
    let account = AccountUsage(historyFile: history) {
      reads.withLock { $0 += 1 }
      return 81.13
    }

    account.take(try usage(percent: 10, spent: 500), plan: "Claude Max")
    try await until { account.creditBalance == 81.13 }
    // More credits spent, so the second take writes a credits line of its own, which carries the cached balance.
    account.take(try usage(percent: 20, spent: 600), plan: "Claude Max")
    try await until { UsageHistory.read(history).contains { $0.kind == "credits" && $0.spent == 6 } }
    #expect(reads.withLock { $0 } == 1)
    #expect(UsageHistory.read(history).last { $0.kind == "credits" }?.balance == 81.13)
    #expect(account.planUsage?.limits.first?.percent == 20)

    account.take(try usage(percent: 30, spent: nil), plan: "Claude Max")
    #expect(account.creditBalance == nil)
  }

  @Test func aFailedFirstBalanceReadRecordsNoBalance() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let reads = Mutex(0)
    let history = directory.appending(path: "usage.jsonl")
    let account = AccountUsage(historyFile: history) {
      reads.withLock { $0 += 1 }
      throw CocoaError(.fileReadUnknown)
    }

    account.take(try usage(percent: 10, spent: 500), plan: "Claude Max")
    try await until { UsageHistory.read(history).contains { $0.kind == "credits" } }
    #expect(reads.withLock { $0 } == 1)
    #expect(UsageHistory.read(history).last { $0.kind == "credits" }?.balance == nil)
    #expect(account.creditBalance == nil)
    #expect(account.planUsage != nil)
  }
}
