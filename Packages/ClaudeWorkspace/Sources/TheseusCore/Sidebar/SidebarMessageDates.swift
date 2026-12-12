import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Observation

/// Reads timestamps for unopened conversations without loading their full transcripts into the workspace.
@MainActor @Observable
public final class SidebarMessageDates {
  public static let shared = SidebarMessageDates()

  private struct Entry {
    let updatedAt: Date
    let messageAt: Date?
  }

  private var entries: [URL: Entry] = [:]
  @ObservationIgnored private var reading: Set<URL> = []

  public func date(for session: Session) -> Date? {
    let inMemory = session.transcript.messages.reversed().lazy.compactMap { message in
      isSidebarMessage(message.raw) ? message.timestamp : nil
    }.first
    guard let file = session.transcriptFile else { return inMemory }

    let updatedAt = session.updatedAt
    let entry = entries[file]

    if entry?.updatedAt != updatedAt, reading.insert(file).inserted {
      Task {
        let messageAt = await Self.read(file)
        reading.remove(file)
        entries[file] = Entry(updatedAt: updatedAt, messageAt: messageAt)
      }
    }

    guard let onDisk = entry?.messageAt else { return inMemory }

    return inMemory.map { max($0, onDisk) } ?? onDisk
  }

  @concurrent private static func read(_ file: URL) async -> Date? {
    do {
      return try sidebarLastMessage(in: file)
    } catch {
      log.error("Could not read the last message date for \(file.lastPathComponent): \(error.localizedDescription)")
      return nil
    }
  }
}

/// Reads backward from the tail, expanding the search when the newest prompt or reply is farther back.
public func sidebarLastMessage(in file: URL) throws -> Date? {
  let handle = try FileHandle(forReadingFrom: file)
  defer { try? handle.close() }

  let end = try handle.seekToEnd()
  var length = min(end, 65_536)

  while length > 0 {
    let start = end - length
    try handle.seek(toOffset: start)
    let tail = try handle.read(upToCount: Int(length)) ?? Data()
    let lines = tail.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)

    // The first line may start partway through a message when we read from the middle of the file.
    for line in lines.dropFirst(start == 0 ? 0 : 1).reversed() {
      guard let raw = try? JSONValue(parsing: Data(line)), isSidebarMessage(raw), let timestamp = raw["timestamp"]?.string else { continue }

      if let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp)) ?? (try? Date.ISO8601FormatStyle().parse(timestamp)) { return date }
    }

    if start == 0 { break }

    length = min(end, length * 2)
  }

  return nil
}

private func isSidebarMessage(_ raw: JSONValue) -> Bool {
  let kind = raw["type"]?.string
  let queued = raw["attachment"]

  if kind == "attachment" { return queued?["type"]?.string == "queued_command" && queued?["humanTurn"]?.bool == true }

  guard kind == "user" || kind == "assistant", raw["parent_tool_use_id"]?.string == nil, raw["isSidechain"]?.bool != true,
    raw["isMeta"]?.bool != true, raw["isCompactSummary"]?.bool != true, raw["turnOrigin"]?.string != "task_notification",
    raw["origin"]?["kind"]?.string != "task-notification",
    let content = raw["message"]?["content"] else { return false }

  if let text = content.string { return !text.allSatisfy(\.isWhitespace) }

  return content.array?.contains { block in
    switch block["type"]?.string {
    case "text": block["text"]?.string?.allSatisfy(\.isWhitespace) == false
    case "image", "document": true
    default: false
    }
  } ?? false
}
