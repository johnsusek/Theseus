import ClaudeEngine
import Foundation
import TheseusCore

/// Answers an app's `theseus.ask` with one confined turn. Each app gets `AskBudget.daily` calls a day.
@MainActor
final class AppAsk {
  private var inFlight: Set<String> = []
  private let file = LocalArtifacts.library.appending(path: "asks.json")
  private static let systemPrompt = "You answer questions from a small app. Reply with the answer only, in plain text, as briefly as the question allows."

  func ask(_ prompt: String, for folder: URL) async throws -> String {
    guard prompt.utf8.count <= 64 << 10 else { throw ToolFailure("ask(_:) takes at most 64 KB of text.") }
    let path = folder.standardizedFileURL.path
    guard inFlight.insert(path).inserted else { throw ToolFailure("This app already has a question in progress.") }
    defer { inFlight.remove(path) }

    guard try spend(folder) else { throw ToolFailure("This app has asked \(AskBudget.daily) questions today, its daily limit.") }

    return try await Self.confined(prompt, systemPrompt: Self.systemPrompt, for: folder.lastPathComponent)
  }

  /// One turn of a Haiku session with no tools, in an empty folder made for the call. Its result text, which never reaches a session
  /// with tools.
  static func confined(_ prompt: String, systemPrompt: String, for name: String, limit: Duration = .seconds(60)) async throws -> String {
    let scratch = FileManager.default.temporaryDirectory.appending(path: "theseus-ask-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { discard(scratch) }

    var options = confinedOptions(in: scratch)
    options.model = "haiku"
    options.tools = []
    options.systemPrompt = systemPrompt
    return try await run(prompt, options: options, for: name, limit: limit)
  }

  /// A session in `folder` with no settings files, no MCP servers, no project instructions, no memory and no saved transcript.
  static func confinedOptions(in folder: URL) -> SessionOptions {
    var options = SessionOptions(workingDirectory: folder)
    options.settingSources = []
    options.strictMcpConfig = true
    options.noSessionPersistence = true
    options.includePartialMessages = false
    options.environment = ["ENABLE_CLAUDEAI_MCP_SERVERS": "false", "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]
    return options
  }

  /// Sends one prompt and waits for the result, at most `limit`.
  static func run(_ prompt: String, options: SessionOptions, for name: String, limit: Duration) async throws -> String {
    let session = ClaudeSession(options: options)
    let events = session.events

    do {
      _ = try await session.start()
      _ = try await session.send(prompt)
    } catch {
      await session.close()
      throw error
    }

    do {
      let answer = try await withThrowingTaskGroup { group in
        group.addTask { try await Self.answer(in: events, for: name) }
        group.addTask {
          try await Task.sleep(for: limit)
          throw ToolFailure("Claude took longer than \(limit.formatted(.units(allowed: [.seconds, .minutes], width: .wide))) to answer.")
        }

        defer { group.cancelAll() }

        return try await group.next()!
      }

      await session.close()
      return answer
    } catch {
      await session.close()
      throw error
    }
  }

  /// The result's text. The init message's tools and MCP servers go to the log, so a check can see the session had none.
  private nonisolated static func answer(in events: AsyncStream<SessionEvent>, for name: String) async throws -> String {
    for await event in events {
      guard case .message(let message) = event else { continue }

      switch message.kind {
      case .systemInit(let start):
        log.info("Confined session for \(name, privacy: .public): tools \(start.tools, privacy: .public), MCP servers \(start.mcpServers.map(\.name), privacy: .public)")
      case .result(let result):
        guard !result.isError, let text = result.result else { throw ToolFailure("Claude did not answer: \((result.errors ?? []).joined(separator: " "))") }

        return text
      default:
        continue
      }
    }

    throw ToolFailure("Claude stopped before answering.")
  }

  /// Counts the call against the app's budget for today, saved so a relaunch does not reset it.
  private func spend(_ folder: URL) throws -> Bool {
    var budget: AskBudget

    do {
      budget = try JSONDecoder().decode(AskBudget.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      budget = AskBudget()
    }

    guard budget.spend(folder.standardizedFileURL.path, on: .now) else { return false }

    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(budget).write(to: file, options: .atomic)
    return true
  }

  private static func discard(_ scratch: URL) {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      log.error("Ask folder \(scratch.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }
}
