import ClaudeWorkspace
import Foundation
import Observation

/// The Stats window's data. The collector lives only while the window is open, over the records folder the agent also writes.
@MainActor @Observable
final class StatsModel {
  private static let periodKey = "StatsPeriod"

  private(set) var report: StatsReport?
  private(set) var quota: QuotaReport?
  /// Files folded of files to fold, while a scan runs with nothing on screen yet.
  private(set) var progress: (done: Int, total: Int)?
  private(set) var loadedAt: Date?
  @ObservationIgnored private var collector: StatsCollector?
  @ObservationIgnored private var loading: Task<Void, Never>?

  var period = StatsPeriod(rawValue: UserDefaults.standard.string(forKey: periodKey) ?? "") ?? .week {
    didSet { UserDefaults.standard.set(period.rawValue, forKey: Self.periodKey) }
  }


  func load() {
    guard loading == nil else { return }

    let collector = collector ?? StatsCollector(folder: URL.applicationSupportDirectory.appending(path: "Theseus/Stats"))
    self.collector = collector

    loading = Task {
      let report = await collector.report { done, total in Task { @MainActor [weak self] in self?.showProgress(done, total) } }
      self.report = report
      progress = nil
      quota = await collector.quota()
      loadedAt = .now
      loading = nil
    }
  }

  /// Drops the collector and its records when the window closes, once a running scan ends; the report stays for the next open.
  func release() { collector = nil }

  private func showProgress(_ done: Int, _ total: Int) {
    guard loading != nil, report == nil, total > 0 else { return }

    progress = (done, total)
  }
}
