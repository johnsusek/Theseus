import Foundation

/// The files Theseus and its agent share in `~/Library/Application Support/Theseus/Triggers`: the registry Theseus writes, each
/// trigger's run log the agent writes, and the requests either side drops for a run.
struct TriggerStore: Sendable {
  let folder: URL

  static let standard = TriggerStore(folder: URL.applicationSupportDirectory.appending(path: "Theseus/Triggers", directoryHint: .isDirectory))

  var registryFile: URL { folder.appending(path: "registry.json") }
  var requestsFolder: URL { folder.appending(path: "requests", directoryHint: .isDirectory) }
  var runsFolder: URL { folder.appending(path: "runs", directoryHint: .isDirectory) }

  /// A trigger's run log, named by a hash of its file's path.
  func runsFile(_ path: String) -> URL { runsFolder.appending(path: TriggerFile.hash(Data(path.utf8)).prefix(16) + ".json") }

  func readRegistry() -> TriggerRegistry { read(registryFile) ?? TriggerRegistry() }

  func writeRegistry(_ registry: TriggerRegistry) throws { try write(registry, to: registryFile) }

  func readRuns(_ path: String) -> [TriggerRun] { read(runsFile(path)) ?? [] }

  func writeRuns(_ runs: [TriggerRun], for path: String) throws { try write(runs, to: runsFile(path)) }

  /// Asks the agent to run the trigger at `path` now.
  func requestRun(_ path: String) throws {
    try write(TriggerRequest(path: path), to: requestsFolder.appending(path: UUID().uuidString + ".json"))
  }

  /// Takes every waiting request, oldest first, removing each file.
  func takeRequests() -> [TriggerRequest] {
    let files = (try? FileManager.default.contentsOfDirectory(at: requestsFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
    let dated = files.filter { $0.pathExtension == "json" }.map { ($0, (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }

    return dated.sorted { $0.1 < $1.1 }.compactMap { file, _ in
      let request: TriggerRequest? = read(file)
      try? FileManager.default.removeItem(at: file)
      return request
    }
  }

  private func read<Value: Decodable>(_ url: URL) -> Value? {
    guard let data = try? Data(contentsOf: url) else { return nil }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(Value.self, from: data)
  }

  private func write(_ value: some Encodable, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }
}

/// What Theseus has approved: each trigger file with the hash it had when approved, the ones paused, and the switch that pauses all.
struct TriggerRegistry: Codable, Equatable, Sendable {
  struct Entry: Codable, Equatable, Sendable {
    var hash: String
    var approvedAt: Date
    var paused = false
  }

  var pausedAll = false
  /// Approved triggers by file path.
  var triggers: [String: Entry] = [:]
}

struct TriggerRequest: Codable, Equatable, Sendable {
  var path: String
}

/// One run of a trigger, newest last in its log.
struct TriggerRun: Codable, Equatable, Sendable {
  enum Outcome: String, Codable, Sendable {
    case running, succeeded, skipped, failed, blocked
  }

  enum Cause: String, Codable, Sendable {
    case schedule, file, request
  }

  var id = UUID()
  var cause: Cause
  /// The schedule time a scheduled run covers.
  var scheduledFor: Date?
  var started: Date
  var ended: Date?
  var outcome: Outcome
  var session: String?
  /// The model's last reply, the gate's output when it skipped, or what went wrong.
  var summary: String?

  /// Runs a log keeps; older ones drop off.
  static let kept = 50
}
