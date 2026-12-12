import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusUI

/// One session as a side query sees it, each text cut short.
struct SessionDigest: Encodable {
  let id: String
  let title: String
  let firstPrompt: String?
  let lastReply: String?
  let lastActive: String
  let status: String

  @MainActor
  init(_ session: Session) {
    let cut = { (text: String?) in text.map { String($0.prefix(300)) } }
    id = session.id
    title = String(session.rowTitle.prefix(120))
    firstPrompt = cut(session.firstPrompt)
    lastReply = cut(session.closing)
    lastActive = session.lastActive.formatted(.iso8601)
    status = "\(SidebarStatus(session))"
  }
}

/// Asks Haiku one question about `sessions`, sent as JSON lines after `instructions`, through the workspace's `claude`.
@MainActor
func sideQuery<Answer: Decodable>(_ instructions: String, sessions: [Session], system: String, schema: JSONValue, as type: Answer.Type) async throws -> Answer {
  guard let app = NSApp.delegate as? AppDelegate else { throw EngineError.notRunning }

  let installation: ClaudeInstallation

  if let known = app.workspace.installation {
    installation = known
  } else {
    installation = try await ClaudeInstallation.locate()
  }

  let encoder = JSONEncoder()
  encoder.outputFormatting = [.withoutEscapingSlashes]
  let lines = try sessions.map { String(decoding: try encoder.encode(SessionDigest($0)), as: UTF8.self) }
  let prompt = ([instructions, ""] + lines).joined(separator: "\n")
  return try await ClaudeCLI(installation: installation, workingDirectory: .temporaryDirectory).query(prompt, system: system, schema: schema, as: type)
}
