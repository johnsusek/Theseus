import ClaudeWorkspace
import Foundation

/// Keeps readers for a few recent conversations so indexing a new turn can reuse the decoded prefix.
struct SearchHistoryCache {
  static let sessionLimit = 4
  static let byteLimit = 64 * 1024 * 1024

  struct Candidate {
    let file: URL
    let updatedAt: Date
    let bytes: Int
  }

  private struct Entry {
    var reader = TranscriptHistoryReader()
    var transcript = Transcript()
  }

  private var entries: [URL: Entry] = [:]
  private var retained: [URL: Candidate] = [:]

  mutating func retain(_ candidates: [Candidate], listed: Set<String>) {
    // A running session is absent from the indexer's sources until its next turn finishes.
    let unlisted = retained.values.filter { !listed.contains($0.file.path) && entries[$0.file] != nil && FileManager.default.fileExists(atPath: $0.file.path) }
    let recent = (candidates + unlisted).sorted { $0.updatedAt > $1.updatedAt }
    var keep: [URL: Candidate] = [:]
    var remainingBytes = Self.byteLimit

    for candidate in recent where candidate.bytes <= remainingBytes {
      keep[candidate.file] = candidate
      remainingBytes -= candidate.bytes

      if keep.count == Self.sessionLimit { break }
    }

    retained = keep
    entries = entries.filter { keep[$0.key] != nil }
  }

  mutating func read(_ file: URL) throws -> Transcript {
    var entry = entries.removeValue(forKey: file) ?? Entry()

    if let updated = try entry.reader.read(file, leavesLastTurnOpen: false, keepsAgentsActive: false) {
      entry.transcript = updated
    }

    if retained[file] != nil { entries[file] = entry }

    return entry.transcript
  }
}
