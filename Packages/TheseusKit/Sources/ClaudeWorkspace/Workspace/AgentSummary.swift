import ClaudeEngine
import Foundation

/// What the session list needs from one subagent: its transcript's summary, under the id `agent-<id>`, its meta, and its parent.
struct AgentSummary: Sendable {
  let summary: TranscriptSummary
  let agent: SessionAgent
  let description: String?
  /// The session, or for a nested agent the agent, whose Agent call started it.
  let parentId: String
  /// When its transcript or meta last changed.
  let stamp: Date

  struct Scan: Sendable {
    let ids: [String]
    let summaries: [AgentSummary]
    let unreadable: [URL]
  }

  static func directory(of sessionId: String, in folder: URL) -> URL { folder.appending(path: "\(sessionId)/subagents") }

  /// The subagents in `<folder>/<sessionId>/subagents` that have a meta naming their Agent call, leaving out the ones whose files are
  /// unchanged since the dates in `unchanged`. A nested agent's parent is the agent whose transcript holds its Agent call.
  static func read(of sessionId: String, in folder: URL, unchanged: [String: Date]) throws -> Scan {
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

      let call = Data("\"\(toolUseId)\"".utf8)
      var caller: URL?

      if (meta.spawnDepth ?? 1) > 1 {
        caller = files.first { other in
          guard other != file else { return false }

          do {
            return try Data(contentsOf: other).range(of: call) != nil
          } catch {
            log.error("Subagent \(other.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
            return false
          }
        }
      }

      return AgentSummary(
        summary: summary,
        agent: SessionAgent(toolUseId: toolUseId, type: meta.agentType, isFinished: meta.finished == true),
        description: meta.description,
        parentId: caller?.deletingPathExtension().lastPathComponent ?? sessionId,
        stamp: stamp
      )
    }

    return Scan(ids: files.map { $0.deletingPathExtension().lastPathComponent }, summaries: summaries, unreadable: unreadable)
  }
}
