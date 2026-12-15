import Foundation
import StatsSnapshot
import WidgetKit
import WidgetViews
import os

private let widgetLog = Logger(subsystem: "net.johnsolo.Theseus", category: "widgets")

struct SnapshotEntry: TimelineEntry {
  let date: Date
  /// Nil when the agent has written no snapshot yet, or it does not decode.
  let snapshot: StatsSnapshot?
}

/// Reads the snapshot the agent writes; it reads nothing else. The agent cannot ask WidgetKit to reload, so the timeline asks again
/// every 5 minutes, which is how often the agent rebuilds it, or every minute until the agent has written its first snapshot.
struct SnapshotProvider: TimelineProvider {
  func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .sample) }

  func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
    completion(SnapshotEntry(date: .now, snapshot: context.isPreview ? read() ?? .sample : read()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
    let snapshot = read()
    completion(Timeline(entries: [SnapshotEntry(date: .now, snapshot: snapshot)], policy: .after(.now.addingTimeInterval(snapshot == nil ? 60 : 5 * 60))))
  }

  private func read() -> StatsSnapshot? {
    guard let container = StatsSnapshot.container else {
      widgetLog.error("No container for app group \(StatsSnapshot.appGroup, privacy: .public)")
      return nil
    }

    do {
      return try StatsSnapshot.read(from: StatsSnapshot.file(in: container))
    } catch {
      widgetLog.error("Snapshot unreadable: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
}
