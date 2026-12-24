import ClaudeEngine
import Foundation

/// The account's plan limits and usage credits, as the live session that read them last reported, and their history on disk.
@MainActor @Observable
public final class AccountUsage {
  /// The account's plan limits, as the live session that read them last reported.
  public private(set) var planUsage: PlanUsage?
  /// The plan as the CLI names it, such as `Claude Max`.
  public private(set) var planName: String?
  /// The purchased usage credits left, read while credits are on; nil until read or when the read failed.
  public private(set) var creditBalance: Double?
  @ObservationIgnored private var balanceReadAt: Date?
  @ObservationIgnored private let historyFile: URL
  @ObservationIgnored private let readBalance: @Sendable () async throws -> Double

  /// Usage that records to `historyFile` and reads the credit balance with `readBalance`, which tests replace.
  public init(historyFile: URL = UsageHistory.file, readBalance: @escaping @Sendable () async throws -> Double = PrepaidCredits.balance) {
    self.historyFile = historyFile
    self.readBalance = readBalance
  }

  /// Takes the plan usage and plan name a live session read, reads the credit balance with them and writes usage and balance to the usage history.
  public func take(_ usage: PlanUsage, plan: String?) {
    planUsage = usage
    planName = plan
    // The balance is an HTTP read of its own, so it is read at most once a minute and only while credits are on.
    let readsBalance = usage.credits != nil && balanceReadAt.map { Date.now.timeIntervalSince($0) > 60 } != false

    if readsBalance { balanceReadAt = .now }

    if usage.credits == nil { creditBalance = nil }

    Task { [weak self, historyFile, readBalance] in
      var balance = self?.creditBalance

      if readsBalance {
        do {
          balance = try await readBalance()
        } catch {
          balance = nil
          log.error("Credit balance not read: \(error.localizedDescription, privacy: .public)")
        }

        self?.creditBalance = balance
      }

      let recorded = usage.credits == nil ? nil : balance
      await Task.detached {
        do {
          try UsageHistory.record(usage, balance: recorded, in: historyFile)
        } catch {
          log.error("Usage history not written: \(error.localizedDescription, privacy: .public)")
        }
      }.value
    }
  }
}
