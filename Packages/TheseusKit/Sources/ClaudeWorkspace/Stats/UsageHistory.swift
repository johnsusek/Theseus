import ClaudeEngine
import Foundation

/// Every change of a plan limit as one JSON line in `usage.jsonl`, so a window's percent outlives its reset. The app and the agent both
/// append, so each append holds a lock on the file while it finds each limit's last line.
public enum UsageHistory {
  public struct Line: Codable, Equatable, Sendable {
    public var at: Date
    public var kind: String
    /// The model a scoped limit covers.
    public var scope: String?
    public var percent: Double
    /// Rounded to the second, since the CLI's fractional seconds vary between readings of one window.
    public var resetsAt: Date?

    var key: String { "\(kind)/\(scope ?? "")" }
  }

  public static let file = URL.applicationSupportDirectory.appending(path: "Theseus/Stats/usage.jsonl")

  /// Every line in the file, oldest first; an unreadable line is skipped and a missing file reads as none.
  public static func read(_ file: URL = file) -> [Line] {
    guard let data = try? Data(contentsOf: file) else { return [] }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Line.self, from: $0) }
  }

  /// Appends a line for each limit whose percent or reset differs from its last line, and returns the lines written.
  @discardableResult
  public static func record(_ usage: PlanUsage, at date: Date = .now, in file: URL = file) throws -> [Line] {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(file.path, O_RDWR | O_CREAT | O_APPEND, 0o644)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path]) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    flock(descriptor, LOCK_EX)
    defer { flock(descriptor, LOCK_UN) }

    var last: [String: Line] = [:]

    for line in read(file) { last[line.key] = line }

    let changed = usage.limits.map { limit in
      let resets = limit.resetsAt.flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)) }
      return Line(at: date, kind: limit.kind, scope: limit.scopeName, percent: limit.percent, resetsAt: resets.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) })
    }.filter { line in
      guard let previous = last[line.key] else { return true }

      return previous.percent != line.percent || previous.resetsAt != line.resetsAt
    }

    guard !changed.isEmpty else { return [] }

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = .sortedKeys
    var data = Data()

    for line in changed {
      data.append(try encoder.encode(line))
      data.append(UInt8(ascii: "\n"))
    }

    try handle.write(contentsOf: data)
    return changed
  }
}
