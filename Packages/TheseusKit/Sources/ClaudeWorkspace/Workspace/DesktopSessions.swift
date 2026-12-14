import ClaudeEngine
import Foundation

/// What the Claude desktop app knows about whether a session was read: when its last turn ended there, and until when it was on screen.
public struct DesktopMarks: Sendable, Equatable {
  public var turnEndedAt: Date?
  /// The moment the app switched to another session after this one; `distantFuture` while this one is still shown. Nil if it was never shown.
  public var seenUntil: Date?
  /// The CLI session id of the session that started this one, from the app's `spawnedFrom`.
  public var parentId: String?
}

/// Reads the desktop app's `claude-code-sessions/<account>/<org>/local_*.json` files, decoding only the ones changed since the last read.
struct DesktopSessions: Sendable {
  private struct Entry: Decodable, Sendable {
    struct Spawn: Decodable, Sendable { let sessionId: String }

    let sessionId: String
    let spawnedFrom: Spawn?
    let cliSessionId: String?
    let lastFocusedAt: Double?
    let lastTurnEdgeAt: Double?
  }

  private var entries: [URL: (modified: Date, entry: Entry)] = [:]

  /// Marks by CLI session id. The app shows one session at a time, so a session stays on screen from its focus until the next focus of any other.
  mutating func read(_ directory: URL) -> [String: DesktopMarks] {
    let files = FileManager.default
    let keys: [URLResourceKey] = [.contentModificationDateKey]
    var accounts: [URL] = []

    do {
      accounts = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Desktop sessions \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }

    // Each level can hold files such as .DS_Store, which list nothing.
    let folders = accounts.flatMap { account -> [URL] in
      do {
        return try files.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)
      } catch {
        return []
      }
    }
    let sessionFiles = folders.flatMap { folder -> [URL] in
      do {
        return try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys).filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
      } catch {
        return []
      }
    }
    var fresh: [URL: (modified: Date, entry: Entry)] = [:]

    for file in sessionFiles {
      let modified: Date?

      do {
        modified = try file.resourceValues(forKeys: Set(keys)).contentModificationDate
      } catch CocoaError.fileReadNoSuchFile {
        continue
      } catch {
        log.error("Desktop session \(file.path, privacy: .public) not dated: \(error.localizedDescription, privacy: .public)")
        continue
      }

      guard let modified else { continue }

      if let cached = entries[file], cached.modified == modified {
        fresh[file] = cached
        continue
      }

      // A file caught half written fails to decode and is read again on the next call.
      do {
        fresh[file] = (modified, try JSONDecoder().decode(Entry.self, from: Data(contentsOf: file)))
      } catch {
        continue
      }
    }

    entries = fresh

    let focuses = Set(fresh.values.compactMap(\.entry.lastFocusedAt)).sorted()
    let nextFocus = Dictionary(uniqueKeysWithValues: zip(focuses, focuses.dropFirst()))
    // `spawnedFrom` names the parent by the app's own `local_` id.
    let cliIds = Dictionary(fresh.values.map { ($0.entry.sessionId, $0.entry.cliSessionId) }) { first, _ in first }
    var marks: [String: DesktopMarks] = [:]

    for (_, entry) in fresh.values {
      guard let id = entry.cliSessionId else { continue }

      let seenUntil = entry.lastFocusedAt.map { nextFocus[$0].map(Self.date) ?? .distantFuture }
      let parentId = entry.spawnedFrom.flatMap { cliIds[$0.sessionId] ?? nil }
      marks[id] = DesktopMarks(turnEndedAt: entry.lastTurnEdgeAt.map(Self.date), seenUntil: seenUntil, parentId: parentId)
    }

    return marks
  }

  private static func date(_ milliseconds: Double) -> Date { Date(timeIntervalSince1970: milliseconds / 1000) }
}
