import ClaudeEngine
import Foundation
import TheseusStorage

/// Every change of a plan limit as one JSON line in `usage.jsonl`, so a window's percent outlives its reset. The app and the agent both
/// append, so each append holds a lock on the file while it finds each limit's last line.
public enum UsageHistory {
  /// One reading of a limit, or of the credits for a `credits` line.
  public struct Line: Codable, Equatable, Sendable {
    /// When the reading was taken.
    public var at: Date
    /// The limit's kind, such as `weekly_all` or `session`, or `credits`.
    public var kind: String
    /// The model a scoped limit covers.
    public var scope: String?
    /// Percent of the limit used; for a `credits` line, percent of the monthly cap spent.
    public var percent: Double
    /// Rounded to the second, since the CLI's fractional seconds vary between readings of one window.
    public var resetsAt: Date?
    /// A `credits` line's credits spent this month, its monthly cap and the purchased balance left.
    public var spent: Double?
    public var cap: Double?
    public var balance: Double?

    /// What a `credits` line can still spend: the balance, or less when the monthly cap is nearer. Nil without a balance.
    public var creditsLeft: Double? { balance.map { min($0, max((cap ?? .infinity) - (spent ?? 0), 0)) } }

    var key: String { "\(kind)/\(scope ?? "")" }
  }

  /// `Stats/usage.jsonl` in Theseus's Application Support folder.
  public static let file = AppPaths.support.appending(path: "Stats/usage.jsonl")

  /// Every line in the file, oldest first; an unreadable line is skipped and a missing file reads as none.
  public static func read(_ file: URL = file) -> [Line] {
    let data: Data

    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Usage history \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return []
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
      do {
        return try decoder.decode(Line.self, from: line)
      } catch {
        return nil
      }
    }
  }

  /// Appends a line for each limit whose percent or reset differs from its last line, and a `credits` line when the credits spent,
  /// their cap or the balance changed, and returns the lines written.
  @discardableResult
  public static func record(_ usage: PlanUsage, balance: Double?, at date: Date = .now, in file: URL = file) throws -> [Line] {
    var reported = usage.limits.map { limit in
      var resets: Date?

      if let resetsAt = limit.resetsAt {
        do {
          resets = try Date(resetsAt, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon))
        } catch {
          log.error("Usage reset \(resetsAt, privacy: .public) not parsed: \(error.localizedDescription, privacy: .public)")
        }
      }

      return Line(at: date, kind: limit.kind, scope: limit.scopeName, percent: limit.percent, resetsAt: resets.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) })
    }

    if let credits = usage.credits {
      let percent = credits.cap.map { $0 > 0 ? credits.spent / $0 * 100 : 100 } ?? 0
      reported.append(Line(at: date, kind: "credits", percent: percent, spent: credits.spent, cap: credits.cap, balance: balance))
    }

    guard !reported.isEmpty else { return [] }

    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(file.path, O_RDWR | O_CREAT | O_APPEND, 0o644)
    guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path]) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path]) }
    defer { flock(descriptor, LOCK_UN) }

    var reader = try ReverseFileLines(handle)
    var pending = Set(reported.map(\.key))
    var last: [String: Line] = [:]
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    while !pending.isEmpty && reader.offset > 0 {
      for bytes in try reader.nextChunk() where !bytes.isEmpty {
        let line: Line

        do {
          line = try decoder.decode(Line.self, from: bytes)
        } catch {
          // A torn or foreign line is passed over; an earlier one may still hold the key's last value.
          continue
        }

        guard pending.remove(line.key) != nil else { continue }

        last[line.key] = line

        if pending.isEmpty { break }
      }
    }

    let changed = reported.filter { line in
      guard let previous = last[line.key] else { return true }

      return previous.percent != line.percent || previous.resetsAt != line.resetsAt || previous.spent != line.spent || previous.cap != line.cap || previous.balance != line.balance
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
