import Foundation

/// Writes only completed batches between full cursor snapshots. The snapshot token makes old batches safe to ignore.
struct SearchCursorJournal<Entry: Codable> {
  private struct Batch: Codable {
    let checkpoint: UUID
    let entries: [String: Entry]
  }

  let file: URL

  func append(_ entries: [String: Entry], after checkpoint: UUID) throws -> UInt64 {
    let encoded = try JSONEncoder().encode(Batch(checkpoint: checkpoint, entries: entries))
    let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    // A newline before each batch keeps the next write readable after an interrupted append.
    let line = Data([10]) + encoded + Data([10])
    try handle.write(contentsOf: line)
    return try handle.seekToEnd()
  }

  func entries(after checkpoint: UUID) -> [String: Entry] {
    let data: Data

    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    } catch {
      log.error("Search cursor journal not read: \(error.localizedDescription, privacy: .public)")
      return [:]
    }

    var entries: [String: Entry] = [:]
    var damaged = false
    let decoder = JSONDecoder()

    for line in data.split(separator: 10) {
      guard let batch = try? decoder.decode(Batch.self, from: line) else {
        damaged = true
        continue
      }

      if batch.checkpoint == checkpoint { entries.merge(batch.entries) { _, latest in latest } }
    }

    if damaged { log.error("Search cursor journal has an unreadable batch") }

    return entries
  }

  func clear() {
    do {
      try FileManager.default.removeItem(at: file)
    } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
      return
    } catch {
      log.error("Search cursor journal not cleared: \(error.localizedDescription, privacy: .public)")
    }
  }
}
