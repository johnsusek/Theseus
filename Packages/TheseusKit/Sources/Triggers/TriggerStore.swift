import Foundation
import TheseusStorage

/// The files Theseus and its agent share in `~/Library/Application Support/Theseus/Triggers`: the registry Theseus writes, each
/// trigger's run log the agent writes, and the requests either side drops for a run.
public struct TriggerStore: Sendable {
  /// The folder holding the registry, the run logs and the requests.
  public let folder: URL

  /// The store in `~/Library/Application Support/Theseus/Triggers`.
  public static let standard = TriggerStore(folder: AppPaths.support.appending(path: "Triggers", directoryHint: .isDirectory))

  /// The registry, `registry.json`.
  public var registryFile: URL { folder.appending(path: "registry.json") }
  /// The folder of run requests, one JSON file each.
  public var requestsFolder: URL { folder.appending(path: "requests", directoryHint: .isDirectory) }
  /// The folder of run logs, one per trigger.
  public var runsFolder: URL { folder.appending(path: "runs", directoryHint: .isDirectory) }

  /// A trigger's run log, named by a hash of its file's path.
  public func runsFile(_ path: String) -> URL { runsFolder.appending(path: TriggerFile.hash(Data(path.utf8)).prefix(16) + ".json") }

  /// The registry on disk, or an empty one before Theseus first writes it.
  public func readRegistry() throws -> TriggerRegistry { try StoreFile(registryFile, format: .jsonISO8601).read() ?? TriggerRegistry() }

  /// Reads the registry, applies `edit` and writes it back.
  public func updateRegistry(_ edit: (inout TriggerRegistry) -> Void) throws {
    var registry = try readRegistry()
    edit(&registry)
    try StoreFile(registryFile, format: .jsonISO8601).write(registry)
  }

  /// The run log of the trigger at `path`, oldest first; empty before its first run.
  public func readRuns(_ path: String) throws -> [TriggerRun] { try StoreFile(runsFile(path), format: .jsonISO8601).read() ?? [] }

  /// Replaces the run log of the trigger at `path`.
  public func writeRuns(_ runs: [TriggerRun], for path: String) throws { try StoreFile(runsFile(path), format: .jsonISO8601).write(runs) }

  /// Upserts a run and keeps receipts for requests that still need to be removed.
  public func recordRun(_ run: TriggerRun, for path: String) throws {
    var runs = try readRuns(path)

    if let index = runs.firstIndex(where: { $0.id == run.id }) {
      runs[index] = run
    } else {
      runs.append(run)
    }

    try writeRuns(TriggerRun.trimmed(runs) { run in
      guard run.cause == .request else { return false }

      let request = requestsFolder.appending(path: run.id.uuidString + ".json")

      do {
        _ = try FileManager.default.attributesOfItem(atPath: request.path)
        return true
      } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        return false
      } catch {
        return true
      }
    }, for: path)
  }

  /// Asks the agent to run the trigger at `path` now.
  public func requestRun(_ path: String) throws {
    let registry = try readRegistry()
    let read = try TriggerFile.read(URL(filePath: path))
    guard registry.triggers[path]?.hash == read.hash else { throw TriggerRequest.ApprovalRequired() }

    try StoreFile(requestsFolder.appending(path: UUID().uuidString + ".json"), format: .jsonISO8601).write(TriggerRequest(path: path, hash: read.hash))
  }

  /// Every readable request, oldest first, with its file. The agent removes it after recording a final outcome.
  public func waitingRequests() -> [(file: URL, request: TriggerRequest)] {
    let files: [URL]

    do {
      files = try FileManager.default.contentsOfDirectory(at: requestsFolder, includingPropertiesForKeys: [.creationDateKey])
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Requests \(requestsFolder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      return []
    }

    let dated = files.filter { $0.pathExtension == "json" }.map { file -> (URL, Date) in
      do {
        return (file, try file.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast)
      } catch {
        log.error("Request \(file.path, privacy: .public) not dated: \(error.localizedDescription, privacy: .public)")
        return (file, .distantPast)
      }
    }

    return dated.sorted { $0.1 < $1.1 }.compactMap { file, _ in
      do {
        guard let request = try StoreFile<TriggerRequest>(file, format: .jsonISO8601).read() else { return nil }
        let name = file.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: name)?.uuidString == name else {
          log.error("Invalid run request filename: \(file.path, privacy: .public)")
          return nil
        }

        return (file, request)
      } catch let error as DecodingError {
        log.error("Malformed run request \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return nil
      } catch {
        log.error("Run request \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  /// Removes a request's file; one already gone is fine.
  public func finishRequest(_ file: URL) {
    do {
      try FileManager.default.removeItem(at: file)
    } catch CocoaError.fileNoSuchFile {
      return
    } catch {
      log.error("Request \(file.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// A store in `folder`, such as a temporary one in tests.
  public init(folder: URL) {
    self.folder = folder
  }
}

/// What Theseus has approved: each trigger file with the hash it had when approved, the ones paused, and the switch that pauses all.
public struct TriggerRegistry: Codable, Equatable, Sendable {
  /// One approved trigger.
  public struct Entry: Codable, Equatable, Sendable {
    /// The hash of the file and its gate files when approved; a file that hashes otherwise is edited.
    public var hash: String
    /// When the trigger was approved; a schedule counts missed times only from here.
    public var approvedAt: Date
    /// Whether the trigger's own pause is on.
    public var paused = false

    /// An approval of the file that hashed to `hash` at `approvedAt`.
    public init(hash: String, approvedAt: Date, paused: Bool = false) {
      self.hash = hash
      self.approvedAt = approvedAt
      self.paused = paused
    }
  }

  /// Whether Pause All holds every trigger.
  public var pausedAll = false
  /// Approved triggers by file path.
  public var triggers: [String: Entry] = [:]

  /// A registry with the given entries.
  public init(pausedAll: Bool = false, triggers: [String: Entry] = [:]) {
    self.pausedAll = pausedAll
    self.triggers = triggers
  }
}

/// A request to run a trigger now, which the agent picks up from the requests folder.
public struct TriggerRequest: Codable, Equatable, Sendable {
  /// The error a request throws for a trigger that is not approved as it now reads.
  public struct ApprovalRequired: LocalizedError {
    public var errorDescription: String? { String(localized: .triggerRequestApprovalRequired) }
  }

  /// The trigger file's path.
  public let path: String
  /// The file's hash when requested, which must still match its approval.
  public let hash: String

  /// A request to run the trigger at `path` as it hashed to `hash`.
  public init(path: String, hash: String) {
    self.path = path
    self.hash = hash
  }
}

/// One run of a trigger, newest last in its log.
public struct TriggerRun: Codable, Equatable, Sendable {
  /// How a run went: still running, done, skipped by its gate, failed, or blocked by a denied permission.
  public enum Outcome: String, Codable, Sendable {
    case running, succeeded, skipped, failed, blocked
  }

  /// What started the run: its schedule, a file change, a Run Now request, or attachments.
  public enum Cause: String, Codable, Sendable {
    /// `attachments` is an applet trigger's run on files dropped into the applet, which Theseus runs itself.
    case schedule, file, request, attachments
  }

  public var id = UUID()
  /// What started the run.
  public var cause: Cause
  /// The schedule time a scheduled run covers.
  public var scheduledFor: Date?
  /// When the run started.
  public var started: Date
  /// When the run ended; nil while it runs.
  public var ended: Date?
  /// How the run went.
  public var outcome: Outcome
  /// The id of the session the run worked in; nil before the model replies or when it never ran.
  public var session: String?
  /// The model's last reply, the gate's output when it skipped, or what went wrong.
  public var summary: String?

  /// Runs a log keeps; older ones drop off.
  public static let kept = 50

  /// The newest `kept` runs, and the scheduled run with the latest time when it is older than those, since the schedule counts its
  /// missed times from it and a one-time trigger would otherwise fire again.
  public static func trimmed(_ runs: [TriggerRun], keeping keep: (TriggerRun) -> Bool = { _ in false }) -> [TriggerRun] {
    let covering = runs.filter { $0.scheduledFor != nil }.max { ($0.scheduledFor ?? .distantPast) < ($1.scheduledFor ?? .distantPast) }
    let firstRecent = max(0, runs.count - kept)
    return runs.prefix(firstRecent).filter { $0.id == covering?.id || keep($0) } + runs.suffix(kept)
  }

  /// A run with the given fields.
  public init(id: UUID = UUID(), cause: Cause, scheduledFor: Date? = nil, started: Date, ended: Date? = nil, outcome: Outcome, session: String? = nil, summary: String? = nil) {
    self.id = id
    self.cause = cause
    self.scheduledFor = scheduledFor
    self.started = started
    self.ended = ended
    self.outcome = outcome
    self.session = session
    self.summary = summary
  }
}
