import ClaudeWorkspace
import Foundation
import StatsSnapshot

/// Keeps the desktop widgets' snapshot current while one is placed. Transcript changes start a refresh at most once per 5 minutes, and
/// a refresh writes `stats.json` into the app group container only when a section changed. The widgets read it on their own timeline:
/// WidgetKit refuses reload requests from this process (ChronoCoreErrorDomain 27), since it is not the app that contains them.
actor Stats {
  private static let floor: Duration = .seconds(300)
  private let collector = StatsCollector(folder: URL.applicationSupportDirectory.appending(path: "Theseus/Stats"))
  private var watches: [FolderWatch] = []
  private var written: StatsSnapshot?
  private var lastRefresh: ContinuousClock.Instant?
  private var waiting = false

  func start() async {
    guard let container = StatsSnapshot.container else {
      log.error("Stats: no container for app group \(StatsSnapshot.appGroup, privacy: .public)")
      return
    }

    do {
      written = try StatsSnapshot.read(from: StatsSnapshot.file(in: container))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      written = nil
    } catch {
      log.error("Stats: snapshot not read: \(error.localizedDescription, privacy: .public)")
    }

    let transcripts = FolderWatch([Workspace.configDirectory.appending(path: "projects").path], latency: 5) { [weak self] _ in Task { await self?.changed() } }
    // A widget touches its marker whenever the system asks it for a timeline, which is how a newly placed one is found.
    let placement = FolderWatch([container.path]) { [weak self] paths in
      guard paths.contains(where: { $0.contains("/placed/") }) else { return }

      Task { await self?.changed() }
    }
    watches = [transcripts, placement].compactMap(\.self)

    // Day-based values move at midnight with nothing written, so a refresh also runs every 10 minutes.
    while true {
      await changed()

      do {
        try await Task.sleep(for: .seconds(600))
      } catch {
        return
      }
    }
  }

  /// Refreshes now, or once the floor since the last refresh has passed; changes while waiting share that one refresh.
  private func changed() async {
    guard !waiting else { return }

    waiting = true

    if let lastRefresh, written != nil {
      let wait = Self.floor - (ContinuousClock.now - lastRefresh)

      do {
        if wait > .zero { try await Task.sleep(for: wait) }
      } catch {
        waiting = false
        return
      }
    }

    waiting = false
    await refresh()
  }

  private func refresh() async {
    guard let container = StatsSnapshot.container, Self.isPlaced(.efficiency, in: container) else { return }

    lastRefresh = .now
    let snapshot = await collector.snapshot()

    guard snapshot.efficiency != written?.efficiency else { return }

    do {
      try snapshot.write(to: StatsSnapshot.file(in: container))
      written = snapshot
      log.info("Stats: wrote the snapshot")
    } catch {
      log.error("Stats: snapshot not written: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// A widget counts as placed while its marker is under 2 hours old; its timeline asks again every 30 minutes.
  private static func isPlaced(_ kind: WidgetKind, in container: URL) -> Bool {
    let marker = StatsSnapshot.placedMarker(kind, in: container)
    let touched: Date?

    do {
      touched = try marker.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return false
    } catch {
      log.error("Stats: marker \(marker.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return false
    }

    guard let touched else { return false }

    return Date.now.timeIntervalSince(touched) < 2 * 60 * 60
  }
}
