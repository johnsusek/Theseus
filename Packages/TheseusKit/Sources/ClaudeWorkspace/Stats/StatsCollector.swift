import CryptoKit
import Foundation
import StatsSnapshot

/// Keeps per-day counters for every transcript under the CLI's projects folder, folding the lines a file gained when its size or
/// modification date changed, and builds the widgets' snapshot and the Stats window's report from them. Each transcript's counters are saved in
/// `folder/files`, so a relaunch rescans nothing that has not changed, and a transcript deleted since still counts. The agent and the
/// app each run one over the same folder; a record the other process already wrote is used instead of refolding.
public actor StatsCollector {
  private struct FileRecord: Codable {
    var path: String
    var size: Int
    var modified: Date
    /// The project's path, after the worktree rule; empty when the transcript records no working directory.
    var project: String
    /// The conversation's id; a subagent's transcript takes its parent's.
    var sessionId: String
    /// A subagent's type from its `.meta.json`.
    var agentType: String?
    var state: TranscriptStats.State
  }

  private let recordsFolder: URL
  private let projectsDirectory: URL
  private lazy var records: [String: FileRecord] = loadRecords()

  public init(folder: URL, projectsDirectory: URL = Workspace.configDirectory.appending(path: "projects")) {
    recordsFolder = folder.appending(path: "files", directoryHint: .isDirectory)
    self.projectsDirectory = projectsDirectory
  }

  /// Refolds the transcripts changed since the last call and builds the widgets' snapshot.
  public func snapshot(now: Date = .now, calendar: Calendar = .current) -> StatsSnapshot {
    update(now: now, calendar: calendar, progress: nil)
    let keys = SnapshotBuilder.dayKeys(14, endingAt: now, calendar: calendar)
    var merged: [String: DayStats] = [:]

    for record in records.values {
      let days = record.state.reportDays

      for key in keys {
        if let day = days[key] { merged[key, default: DayStats()].add(day) }
      }
    }

    return StatsSnapshot(writtenAt: now, efficiency: SnapshotBuilder.efficiency(merged, today: now, calendar: calendar))
  }

  /// Refolds the transcripts changed since the last call and builds the Stats window's report. `progress` hears files done of files to refold.
  public func report(now: Date = .now, calendar: Calendar = .current, progress: (@Sendable (Int, Int) -> Void)? = nil) -> StatsReport {
    update(now: now, calendar: calendar, progress: progress)
    return buildReport(now: now, calendar: calendar)
  }

  /// Builds both Stats window reports from the same refresh.
  public func reports(history: URL = UsageHistory.file, now: Date = .now, calendar: Calendar = .current, progress: (@Sendable (Int, Int) -> Void)? = nil) -> (activity: StatsReport, quota: QuotaReport) {
    update(now: now, calendar: calendar, progress: progress)
    return (buildReport(now: now, calendar: calendar), buildQuota(history: history, now: now, calendar: calendar))
  }

  private func buildReport(now: Date, calendar: Calendar) -> StatsReport {
    let keys = Set(SnapshotBuilder.dayKeys(ReportBuilder.historyDays, endingAt: now, calendar: calendar))
    var projects: [String: [String: DayStats]] = [:]

    for record in records.values {
      for (key, day) in record.state.reportDays where keys.contains(key) { projects[record.project, default: [:]][key, default: DayStats()].add(day) }
    }

    return ReportBuilder.report(projects, today: now, calendar: calendar)
  }

  /// Refolds the transcripts changed since the last call and builds the quota pages from them and the usage history.
  public func quota(history: URL = UsageHistory.file, now: Date = .now, calendar: Calendar = .current) -> QuotaReport {
    update(now: now, calendar: calendar, progress: nil)
    return buildQuota(history: history, now: now, calendar: calendar)
  }

  private func buildQuota(history: URL, now: Date, calendar: Calendar) -> QuotaReport {
    let sources = records.values.map { QuotaSource(project: $0.project, sessionId: $0.sessionId, agentType: $0.agentType, buckets: $0.state.buckets, turns: $0.state.reportTurns) }
    return QuotaBuilder.report(sources, lines: UsageHistory.read(history), now: now, calendar: calendar)
  }

  /// Folds what changed in the transcripts modified in the report's 84 days whose size or modification date changed.
  private func update(now: Date, calendar: Calendar, progress: (@Sendable (Int, Int) -> Void)?) {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    let since = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -ReportBuilder.historyDays, to: now) ?? now)
    guard let walk = FileManager.default.enumerator(at: projectsDirectory, includingPropertiesForKeys: keys) else {
      log.error("Stats: cannot read \(self.projectsDirectory.path, privacy: .public)")
      return
    }

    var stale: [(file: URL, size: Int, modified: Date)] = []

    for case let file as URL in walk where file.pathExtension == "jsonl" {
      let values: URLResourceValues

      do {
        values = try file.resourceValues(forKeys: Set(keys))
      } catch CocoaError.fileReadNoSuchFile {
        continue
      } catch {
        log.error("Stats: \(file.path, privacy: .public) not dated: \(error.localizedDescription, privacy: .public)")
        continue
      }

      guard let modified = values.contentModificationDate, let size = values.fileSize, modified >= since else { continue }

      if let record = records[file.path], record.size == size, record.modified == modified { continue }

      stale.append((file, size, modified))
    }

    for (index, entry) in stale.enumerated() {
      progress?(index, stale.count)
      let path = entry.file.path

      // The other process may have folded this change already.
      var saved: FileRecord?

      do {
        saved = try JSONDecoder().decode(FileRecord.self, from: Data(contentsOf: recordFile(path)))
      } catch CocoaError.fileReadNoSuchFile {
      } catch {
        log.error("Stats: record for \(path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      }

      if let saved, saved.size == entry.size, saved.modified == entry.modified {
        records[path] = saved
        continue
      }

      let isAgent = entry.file.deletingLastPathComponent().lastPathComponent == "subagents"
      let sessionId = isAgent ? entry.file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent : entry.file.deletingPathExtension().lastPathComponent
      var meta: [String: Any]?

      if isAgent {
        let metaFile = entry.file.deletingPathExtension().appendingPathExtension("meta.json")

        do {
          meta = try JSONSerialization.jsonObject(with: Data(contentsOf: metaFile)) as? [String: Any]
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
          log.error("Stats: \(metaFile.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        }
      }

      do {
        let state = try TranscriptStats.fold(entry.file, from: records[path]?.state, calendar: calendar)
        let project = state.workingDirectory.map { directory in
          let url = URL(filePath: directory, directoryHint: .isDirectory)
          return (Workspace.worktree(of: url)?.project ?? url).standardizedFileURL.path
        }
        let record = FileRecord(path: path, size: entry.size, modified: entry.modified, project: project ?? "", sessionId: sessionId, agentType: meta?["agentType"] as? String, state: state)
        records[path] = record
        try save(record)
      } catch {
        log.error("Stats: \(path, privacy: .public) not counted: \(error.localizedDescription, privacy: .public)")
      }
    }

    progress?(stale.count, stale.count)
  }

  private func recordFile(_ path: String) -> URL {
    let hash = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)
    return recordsFolder.appending(path: hash + ".json")
  }

  private func save(_ record: FileRecord) throws {
    try FileManager.default.createDirectory(at: recordsFolder, withIntermediateDirectories: true)
    try JSONEncoder().encode(record).write(to: recordFile(record.path), options: .atomic)
  }

  private func loadRecords() -> [String: FileRecord] {
    var files: [URL] = []

    do {
      files = try FileManager.default.contentsOfDirectory(at: recordsFolder, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Stats: \(self.recordsFolder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    var loaded: [String: FileRecord] = [:]

    for file in files where file.pathExtension == "json" {
      do {
        let record = try JSONDecoder().decode(FileRecord.self, from: Data(contentsOf: file))
        loaded[record.path] = record
      } catch {
        log.error("Stats: unreadable record \(file.lastPathComponent, privacy: .public), dropped: \(error.localizedDescription, privacy: .public)")

        do {
          try FileManager.default.removeItem(at: file)
        } catch {
          log.error("Stats: record \(file.lastPathComponent, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
        }
      }
    }

    return loaded
  }
}
