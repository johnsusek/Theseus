import ClaudeWorkspace
import Foundation
import StatsSnapshot

/// Keeps the desktop widgets' snapshot current from the usage history. A change to `usage.jsonl` rebuilds it right away, and a rebuild
/// every 5 minutes moves the curves' "now" and the forecast while nothing is spent, so each rebuild writes `stats.json`. The widgets
/// read it on their own timeline: WidgetKit refuses reload requests from this process (ChronoCoreErrorDomain 27), since it is not the
/// app that contains them.
actor Stats {
  private var watch: FolderWatch?

  func start() async {
    let folder = UsageHistory.file.deletingLastPathComponent()

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      log.error("Stats: \(folder.path, privacy: .public) not created: \(error.localizedDescription, privacy: .public)")
    }

    watch = FolderWatch([folder.path], latency: 2) { [weak self] paths in
      guard paths.contains(where: { $0.hasSuffix(UsageHistory.file.lastPathComponent) }) else { return }

      Task { await self?.refresh() }
    }

    while true {
      refresh()

      do {
        try await Task.sleep(for: .seconds(300))
      } catch {
        return
      }
    }
  }

  private func refresh() {
    guard let container = StatsSnapshot.container else {
      log.error("Stats: no container for app group \(StatsSnapshot.appGroup, privacy: .public)")
      return
    }

    do {
      try StatsSnapshot(history: UsageHistory.read()).write(to: StatsSnapshot.file(in: container))
    } catch {
      log.error("Stats: snapshot not written: \(error.localizedDescription, privacy: .public)")
    }
  }
}
