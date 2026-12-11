import CryptoKit
import Foundation
import StatsSnapshot
import os

private let log = Logger(subsystem: "net.johnsolo.Theseus", category: "stats")

/// Keeps per-day counters for every transcript under the CLI's projects folder, refolding a file only when its size or modification
/// date changed, and builds the widgets' snapshot from them. Each transcript's counters are saved in `folder/files`, so a relaunch
/// rescans nothing that has not changed, and a transcript deleted since still counts.
public actor StatsCollector {
  private struct FileRecord: Codable {
    var path: String
    var size: Int
    var modified: Date
    var days: [String: DayStats]
  }

  private let recordsFolder: URL
  private let projectsDirectory: URL
  private lazy var records: [String: FileRecord] = loadRecords()

  public init(folder: URL, projectsDirectory: URL = Workspace.configDirectory.appending(path: "projects")) {
    recordsFolder = folder.appending(path: "files", directoryHint: .isDirectory)
    self.projectsDirectory = projectsDirectory
  }

  /// Refolds the transcripts changed since the last call, among those modified in the window the snapshot reads, and builds the snapshot.
  public func snapshot(now: Date = .now, calendar: Calendar = .current) -> StatsSnapshot {
    let keys = SnapshotBuilder.dayKeys(14, endingAt: now, calendar: calendar)
    let since = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -14, to: now) ?? now)
    update(modifiedSince: since, calendar: calendar)
    var merged: [String: DayStats] = [:]

    for record in records.values {
      for key in keys {
        if let day = record.days[key] { merged[key, default: DayStats()].add(day) }
      }
    }

    return StatsSnapshot(writtenAt: now, efficiency: SnapshotBuilder.efficiency(merged, today: now, calendar: calendar))
  }

  private func update(modifiedSince since: Date, calendar: Calendar) {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
    guard let walk = FileManager.default.enumerator(at: projectsDirectory, includingPropertiesForKeys: keys) else {
      log.error("Stats: cannot read \(self.projectsDirectory.path, privacy: .public)")
      return
    }

    for case let file as URL in walk where file.pathExtension == "jsonl" {
      guard let values = try? file.resourceValues(forKeys: Set(keys)), let modified = values.contentModificationDate, let size = values.fileSize, modified >= since else { continue }

      let path = file.path
      if let record = records[path], record.size == size, record.modified == modified { continue }

      do {
        let record = FileRecord(path: path, size: size, modified: modified, days: try TranscriptStats.days(in: file, calendar: calendar))
        records[path] = record
        try save(record)
      } catch {
        log.error("Stats: \(path, privacy: .public) not counted: \(error.localizedDescription, privacy: .public)")
      }
    }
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
    let files = (try? FileManager.default.contentsOfDirectory(at: recordsFolder, includingPropertiesForKeys: nil)) ?? []
    var loaded: [String: FileRecord] = [:]

    for file in files where file.pathExtension == "json" {
      guard let record = try? JSONDecoder().decode(FileRecord.self, from: Data(contentsOf: file)) else {
        log.error("Stats: unreadable record \(file.lastPathComponent, privacy: .public), dropped")
        try? FileManager.default.removeItem(at: file)
        continue
      }

      loaded[record.path] = record
    }

    return loaded
  }
}
