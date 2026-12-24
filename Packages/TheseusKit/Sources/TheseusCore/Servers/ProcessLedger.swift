import Foundation
import TheseusStorage

/// The process groups this run of Theseus started, kept in `records/<its pid>.json` from the moment each starts, so a later run
/// can stop what a crash left.
@MainActor
final class ProcessLedger {
  private struct Record: Codable {
    var owner: ProcessMark
    var groups: [ProcessMark]
  }

  private let records: URL
  private var groups: [ProcessMark] = []

  init(records: URL) { self.records = records }

  /// Records the group a server's process leads.
  func add(_ processId: pid_t) {
    guard let group = ProcessMark(processId) else { return }

    groups.append(group)
    save()
  }

  /// Writes the groups that still run to this run's record, or removes the record when none do.
  func save() {
    groups = groups.filter(\.groupIsAlive)

    let file = records.appending(path: "\(getpid()).json")

    guard let owner = ProcessMark(getpid()), !groups.isEmpty else {
      do {
        try FileManager.default.removeItem(at: file)
      } catch CocoaError.fileNoSuchFile {
        return
      } catch {
        log.error("Server record not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      return
    }

    do {
      try StoreFile(file).write(Record(owner: owner, groups: groups))
    } catch {
      log.error("Could not record server groups: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// For quitting: stops every group, killing what has not exited after `grace`, and removes the record.
  func stopEveryGroup(grace: Duration) async {
    await stopProcessGroups(groups.filter(\.groupIsAlive).map(\.id), grace: grace)
    groups = []
    save()
  }

  /// Removes the records of earlier runs of Theseus that are gone and returns their groups that still run. A record whose owner
  /// still runs is another Theseus's, and stays.
  func takeLeftovers() -> [pid_t] {
    let files: [URL]

    do {
      files = try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      files = []
    } catch {
      log.error("Could not list \(self.records.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      files = []
    }

    var stale: [pid_t] = []

    for file in files where file.pathExtension == "json" {
      do {
        guard let record = try StoreFile<Record>(file).read() else { continue }

        if record.owner.isAlive { continue }

        stale += record.groups.filter(\.groupIsAlive).map(\.id)
      } catch {
        log.error("Unreadable server record \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      do {
        try FileManager.default.removeItem(at: file)
      } catch {
        log.error("Server record not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return stale
  }
}

/// A process, told apart from a later one given the same id by when it started.
public struct ProcessMark: Codable, Hashable {
  /// The process id.
  public var id: pid_t
  /// Microseconds since 1970.
  public var started: Int64

  /// The process running as `id` now; nil when there is none.
  public init?(_ id: pid_t) {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(id, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }

    self.id = id
    started = Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec)
  }

  /// Whether this same process still runs, not a later one with its id.
  public var isAlive: Bool { ProcessMark(id) == self }

  /// Whether the process group this process led still has members: the leader runs, or it is gone and others remain. The system
  /// gives no new process the id of a group that still has members, so such a group is still this one.
  public var groupIsAlive: Bool {
    guard let current = ProcessMark(id) else { return kill(-id, 0) == 0 }

    return current == self
  }
}
