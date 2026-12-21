import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Usage

/// Reads the plan limits with Theseus quit, so work in the official app or a terminal still lands in the usage history. A transcript
/// change starts a reading at most once per 10 minutes: a promptless `claude` answers `get_usage` in about 0.3 s, writes no transcript
/// and spends no tokens.
actor UsageProbe {
  private static let floor: Duration = .seconds(600)
  private var watch: FolderWatch?
  private var lastRead: ContinuousClock.Instant?
  private var waiting = false

  func start() async {
    watch = FolderWatch([ClaudePaths.configDirectory.appending(path: "projects").path], latency: 5) { [weak self] _ in Task { await self?.changed() } }
    await changed()
  }

  /// Reads now, or once the floor since the last reading has passed; changes while waiting share that one reading.
  private func changed() async {
    guard !waiting else { return }

    waiting = true

    if let lastRead {
      let wait = Self.floor - (ContinuousClock.now - lastRead)

      do {
        if wait > .zero { try await Task.sleep(for: wait) }
      } catch {
        waiting = false
        return
      }
    }

    waiting = false
    lastRead = .now
    await read()
  }

  private func read() async {
    var options = SessionOptions(workingDirectory: FileManager.default.temporaryDirectory)
    options.strictMcpConfig = true
    options.includePartialMessages = false
    let session = ClaudeSession(options: options)

    do {
      try await session.start()
      let usage = try await session.usage()
      var balance: Double?

      if usage.credits != nil {
        do {
          balance = try await PrepaidCredits.balance()
        } catch {
          log.error("Usage: credit balance not read: \(error.localizedDescription, privacy: .public)")
        }
      }

      let lines = try UsageHistory.record(usage, balance: balance)
      log.info("Usage: read the plan limits, \(lines.count) changed")
    } catch {
      log.error("Usage: plan limits not read: \(error.localizedDescription, privacy: .public)")
    }

    await session.close()
  }
}
