import Foundation

/// The launch scan's reusable summaries, invalidated by either the transcript or the CLI's title sidecar.
enum TranscriptSummaryCache {
  struct FileStamp: Codable, Equatable, Sendable {
    let size: Int
    let modified: Date
    let inode: UInt64

    static func read(_ file: URL) throws -> Self? {
      do {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date,
              let inode = attributes[.systemFileNumber] as? UInt64 else { return nil }

        return Self(size: size, modified: modified, inode: inode)
      } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
        return nil
      }
    }
  }

  struct Stamp: Codable, Equatable, Sendable {
    let transcript: FileStamp
    let title: FileStamp?

    static func read(_ file: URL) -> Self? {
      do {
        guard let transcript = try FileStamp.read(file) else { return nil }

        return Self(transcript: transcript, title: try FileStamp.read(TranscriptSummary.titleFile(for: file)))
      } catch {
        log.error("Transcript \(file.path, privacy: .public) not dated: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  struct Entry: Codable, Equatable, Sendable {
    let stamp: Stamp
    let summary: TranscriptSummary
  }

  typealias Read = (summary: TranscriptSummary?, entry: Entry?)

  static func read(_ file: URL, cached: Entry?) throws -> Read {
    let stamp = Stamp.read(file)

    if let cached, cached.stamp == stamp, cached.summary.file == file { return (cached.summary, cached) }

    let summary = try TranscriptSummary.read(file)
    guard let summary, let stamp, stamp == Stamp.read(file) else { return (summary, nil) }

    return (summary, Entry(stamp: stamp, summary: summary))
  }

  static func load(_ file: URL) -> [String: Entry] {
    do {
      return try PropertyListDecoder().decode([String: Entry].self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    } catch {
      log.error("Transcript summary cache \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return [:]
    }
  }

  static func save(_ entries: [String: Entry], to file: URL) {
    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      try encoder.encode(entries).write(to: file, options: .atomic)
    } catch {
      log.error("Transcript summary cache \(file.path, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
    }
  }
}
