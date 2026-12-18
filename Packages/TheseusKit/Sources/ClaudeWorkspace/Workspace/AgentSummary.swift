import ClaudeEngine
import Foundation

/// What the session list needs from one subagent: its transcript's summary, under the id `agent-<id>`, its meta, and its parent.
struct AgentSummary: Sendable {
  let summary: TranscriptSummary
  let agent: SessionAgent
  let description: String?
  /// The session, or for a nested agent the agent, whose Agent call started it.
  let parentId: String
  let caller: Caller?
  /// When its transcript or meta last changed.
  let stamp: Date

  struct Caller: Sendable {
    let file: URL
    let offset: UInt64

    func contains(_ call: Data) throws -> Bool {
      let handle = try FileHandle(forReadingFrom: file)
      try handle.seek(toOffset: offset)
      return try handle.read(upToCount: call.count) == call
    }
  }

  struct Scan: Sendable {
    let ids: [String]
    let summaries: [AgentSummary]
    let unreadable: [URL]
  }

  static func directory(of sessionId: String, in folder: URL) -> URL { folder.appending(path: "\(sessionId)/subagents") }

  /// The subagents in `<folder>/<sessionId>/subagents` that have a meta naming their Agent call, leaving out the ones whose files are
  /// unchanged since the dates in `unchanged`. A nested agent's parent is the agent whose transcript holds its Agent call.
  static func read(of sessionId: String, in folder: URL, unchanged: [String: Date], callers: [String: Caller] = [:]) throws -> Scan {
    let directory = directory(of: sessionId, in: folder)
    let keys: Set<URLResourceKey> = [.contentModificationDateKey]
    let files: [URL]

    do {
      files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)).filter { $0.pathExtension == "jsonl" }
    } catch CocoaError.fileReadNoSuchFile {
      return Scan(ids: [], summaries: [], unreadable: [])
    }

    var unreadable: [URL] = []
    let summaries: [AgentSummary] = files.compactMap { file in
      let metaFile = SubagentMetadata.sidecar(for: file)
      let dates = [file, metaFile].compactMap { url -> Date? in
        do {
          return try url.resourceValues(forKeys: keys).contentModificationDate
        } catch CocoaError.fileReadNoSuchFile {
          return nil
        } catch {
          log.error("Subagent \(url.path, privacy: .public) not dated: \(error.localizedDescription, privacy: .public)")
          return nil
        }
      }
      let id = file.deletingPathExtension().lastPathComponent
      guard let stamp = dates.max(), unchanged[id] != stamp else { return nil }

      let meta: SubagentMetadata?

      do {
        meta = try SubagentMetadata.load(from: metaFile)
      } catch {
        unreadable.append(metaFile)
        log.error("Subagent meta \(metaFile.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        return nil
      }

      guard let meta, let toolUseId = meta.toolUseId else { return nil }

      let summary: TranscriptSummary?

      do {
        summary = try TranscriptSummary.read(file, isAgent: true)
      } catch {
        unreadable.append(file)
        log.error("Transcript \(file.path, privacy: .public) not summarized: \(error.localizedDescription, privacy: .public)")
        return nil
      }

      guard let summary else { return nil }

      let caller = (meta.spawnDepth ?? 1) > 1 ? findCaller(toolUseId, of: file, among: files, cached: callers[id]) : nil

      return AgentSummary(
        summary: summary,
        agent: SessionAgent(toolUseId: toolUseId, type: meta.agentType, isFinished: meta.finished == true),
        description: meta.description,
        parentId: caller?.file.deletingPathExtension().lastPathComponent ?? sessionId,
        caller: caller,
        stamp: stamp
      )
    }

    return Scan(ids: files.map { $0.deletingPathExtension().lastPathComponent }, summaries: summaries, unreadable: unreadable)
  }

  private static func findCaller(_ toolUseId: String, of file: URL, among siblings: [URL], cached: Caller?) -> Caller? {
    let call = Data("\"\(toolUseId)\"".utf8)

    if let cached, cached.file != file, siblings.contains(cached.file), (try? cached.contains(call)) == true { return cached }

    for sibling in siblings where sibling != file {
      do {
        if let match = try Data(contentsOf: sibling).range(of: call) { return Caller(file: sibling, offset: UInt64(match.lowerBound)) }
      } catch {
        log.error("Subagent \(sibling.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      }
    }

    return nil
  }
}
