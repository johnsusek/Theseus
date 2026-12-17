import Foundation

/// The files Theseus and its agent share in `~/Library/Application Support/Theseus/Triggers`: the registry Theseus writes, each
/// trigger's run log the agent writes, and the requests either side drops for a run.
public struct TriggerStore: Sendable {
  public let folder: URL

  public static let standard = TriggerStore(folder: URL.applicationSupportDirectory.appending(path: "Theseus/Triggers", directoryHint: .isDirectory))

  public var registryFile: URL { folder.appending(path: "registry.json") }
  public var requestsFolder: URL { folder.appending(path: "requests", directoryHint: .isDirectory) }
  public var runsFolder: URL { folder.appending(path: "runs", directoryHint: .isDirectory) }

  /// A trigger's run log, named by a hash of its file's path.
  public func runsFile(_ path: String) -> URL { runsFolder.appending(path: TriggerFile.hash(Data(path.utf8)).prefix(16) + ".json") }

  public func readRegistry() -> TriggerRegistry { read(registryFile) ?? TriggerRegistry() }

  public func writeRegistry(_ registry: TriggerRegistry) throws { try write(registry, to: registryFile) }

  public func readRuns(_ path: String) throws -> [TriggerRun] { try decode(runsFile(path)) ?? [] }

  public func writeRuns(_ runs: [TriggerRun], for path: String) throws { try write(runs, to: runsFile(path)) }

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
    try write(TriggerRequest(path: path), to: requestsFolder.appending(path: UUID().uuidString + ".json"))
  }

  /// Every waiting request, oldest first, with its file. A request stays until `finishRequest` removes it, once the agent has recorded
  /// the run it started, so an agent that stops first finds it again.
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
      guard let request: TriggerRequest = read(file) else {
        finishRequest(file)
        return nil
      }

      return (file, request)
    }
  }

  /// Ties a request waiting behind a run to the trigger version approved now, so it never runs a version approved later.
  public func bindRequest(_ file: URL, to hash: String) throws {
    guard var request: TriggerRequest = try decode(file) else { throw CocoaError(.fileReadNoSuchFile) }

    request.hash = hash
    try write(request, to: file)
  }

  public func finishRequest(_ file: URL) {
    do {
      try FileManager.default.removeItem(at: file)
    } catch CocoaError.fileNoSuchFile {
      return
    } catch {
      log.error("Request \(file.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func read<Value: Decodable>(_ url: URL) -> Value? {
    do {
      return try decode(url)
    } catch {
      log.error("Trigger store \(url.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private func decode<Value: Decodable>(_ url: URL) throws -> Value? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    do {
      return try decoder.decode(Value.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private func write(_ value: some Encodable, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }

  public init(folder: URL) {
    self.folder = folder
  }
}

/// What Theseus has approved: each trigger file with the hash it had when approved, the ones paused, and the switch that pauses all.
public struct TriggerRegistry: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var hash: String
    public var approvedAt: Date
    public var paused = false

    public init(hash: String, approvedAt: Date, paused: Bool = false) {
      self.hash = hash
      self.approvedAt = approvedAt
      self.paused = paused
    }
  }

  public var pausedAll = false
  /// Approved triggers by file path.
  public var triggers: [String: Entry] = [:]

  public init(pausedAll: Bool = false, triggers: [String: Entry] = [:]) {
    self.pausedAll = pausedAll
    self.triggers = triggers
  }
}

public struct TriggerRequest: Codable, Equatable, Sendable {
  public var path: String
  /// The approved hash of the trigger when the agent took the request, set once it waits behind a run.
  public var hash: String?

  public init(path: String, hash: String? = nil) {
    self.path = path
    self.hash = hash
  }
}

/// One run of a trigger, newest last in its log.
public struct TriggerRun: Codable, Equatable, Sendable {
  public enum Outcome: String, Codable, Sendable {
    case running, succeeded, skipped, failed, blocked
  }

  public enum Cause: String, Codable, Sendable {
    case schedule, file, request
  }

  public var id = UUID()
  public var cause: Cause
  /// The schedule time a scheduled run covers.
  public var scheduledFor: Date?
  public var started: Date
  public var ended: Date?
  public var outcome: Outcome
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
