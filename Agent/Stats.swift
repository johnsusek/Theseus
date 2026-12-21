import ClaudeWorkspace
import Foundation
import StatsSnapshot
import TheseusStorage
import Usage

/// Keeps the desktop widgets' snapshot current from the usage history and the transcripts' large contexts. A change to `usage.jsonl`
/// rebuilds it right away, and a rebuild every 5 minutes moves the curves' "now" and the forecast while nothing is spent and picks up
/// new large contexts, so each rebuild writes `stats.json`. The widgets read it on their own timeline: WidgetKit refuses reload requests from this process (ChronoCoreErrorDomain 27), since it is not the
/// app that contains them.
actor Stats {
  private var watch: FolderWatch?
  private var largeContexts = LargeContextScanner(projectsDirectory: ClaudePaths.configDirectory.appending(path: "projects"), label: Workspace.label(ofTranscript:))

  func start() async {
    let folder = UsageHistory.file.deletingLastPathComponent()

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      log.error("Stats: \(folder.path, privacy: .public) not created: \(error.localizedDescription, privacy: .public)")
    }

    watch = FolderWatch([folder.path], latency: 2) { [weak self] changes in
      guard changes.contains(where: { $0.path.hasSuffix(UsageHistory.file.lastPathComponent) }) else { return }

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

    var titles: [String: String] = [:]

    do {
      titles = try Workspace.titles(in: AppPaths.support)
    } catch {
      log.error("Stats: conversation titles not read: \(error.localizedDescription, privacy: .public)")
    }

    do {
      try StatsSnapshot(history: UsageHistory.read(), largeContexts: largeContexts.scan(titles: titles)).write(to: StatsSnapshot.file(in: container))
    } catch {
      log.error("Stats: snapshot not written: \(error.localizedDescription, privacy: .public)")
    }
  }
}
