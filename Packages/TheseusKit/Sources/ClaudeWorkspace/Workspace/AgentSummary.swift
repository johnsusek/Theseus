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
    let found = files.compactMap { file -> (file: URL, id: String, summary: TranscriptSummary, meta: SubagentMetadata, toolUseId: String, stamp: Date)? in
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

      return (file: file, id: id, summary: summary, meta: meta, toolUseId: toolUseId, stamp: stamp)
    }

    // The launch scan has no cached callers, so each sibling is read once for every nested agent at the same time.
    let nested = found.filter { ($0.meta.spawnDepth ?? 1) > 1 }.map { (file: $0.file, toolUseId: $0.toolUseId, cached: callers[$0.id]) }
    let foundCallers = findCallers(nested, among: files)
    let summaries = found.map { agent in
      let caller = foundCallers[agent.file]

      return AgentSummary(
        summary: agent.summary,
        agent: SessionAgent(toolUseId: agent.toolUseId, type: agent.meta.agentType, isFinished: agent.meta.finished == true),
        description: agent.meta.description,
        parentId: caller?.file.deletingPathExtension().lastPathComponent ?? sessionId,
        caller: caller,
        stamp: agent.stamp
      )
    }

    return Scan(ids: files.map { $0.deletingPathExtension().lastPathComponent }, summaries: summaries, unreadable: unreadable)
  }

  /// The sibling transcript holding each nested agent's Agent call, by the agent's file. A cached caller that still holds the call is
  /// kept; the rest come from one read of each sibling, however many agents look for their call in it.
  private static func findCallers(_ agents: [(file: URL, toolUseId: String, cached: Caller?)], among siblings: [URL]) -> [URL: Caller] {
    var found: [URL: Caller] = [:]
    var pending: [(file: URL, call: Data)] = []

    for agent in agents {
      let call = Data("\"\(agent.toolUseId)\"".utf8)

      if let cached = agent.cached, cached.file != agent.file, siblings.contains(cached.file), holds(cached, call) {
        found[agent.file] = cached
      } else {
        pending.append((agent.file, call))
      }
    }

    for sibling in siblings where !pending.isEmpty {
      let data: Data

      do {
        data = try Data(contentsOf: sibling)
      } catch {
        log.error("Subagent \(sibling.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        continue
      }

      pending.removeAll { agent in
        guard agent.file != sibling, let match = data.range(of: agent.call) else { return false }

        found[agent.file] = Caller(file: sibling, offset: UInt64(match.lowerBound))
        return true
      }
    }

    return found
  }

  /// A cached caller whose file shrank or was replaced no longer holds the call, which sends the agent to a full search.
  private static func holds(_ caller: Caller, _ call: Data) -> Bool {
    do {
      return try caller.contains(call)
    } catch {
      return false
    }
  }
}
