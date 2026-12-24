import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// Asks before Claude starts in a folder the CLI has not trusted, because a project's settings can run commands (hooks, MCP servers,
/// a status line) as soon as the process starts. Conversations waiting on the same trust root share one sheet.
@MainActor public enum ProjectTrust {
  struct Required: LocalizedError {
    let folder: URL
    var errorDescription: String? { String(localized: .trustRequired(path: (folder.path as NSString).abbreviatingWithTildeInPath)) }
  }

  /// The applets' conversations run in the agent, each in its applet's panel.
  struct InLibrary: LocalizedError {
    var errorDescription: String? { String(localized: .trustLibrary) }
  }

  private static var asking: [String: Task<Void, any Error>] = [:]
  /// The files whose commands the CLI and Theseus run, which the sheet names when the folder has them.
  private static let commandFiles = [".claude/settings.json", ".claude/settings.local.json", ".mcp.json", ".claude/launch.json"]

  public static func require(_ folder: URL) throws {
    guard !LocalArtifacts.isInLibrary(folder) else { throw InLibrary() }
    guard try WorkspaceTrust.isTrusted(folder) else { throw Required(folder: folder) }
  }

  static func confirm(_ folder: URL, in window: NSWindow?) async throws {
    guard !LocalArtifacts.isInLibrary(folder) else { throw InLibrary() }
    if try WorkspaceTrust.isTrusted(folder) { return }

    let key = WorkspaceTrust.trustRoot(of: folder).path
    if let question = asking[key] { return try await question.value }

    let question = Task {
      guard await ask(about: folder, in: window) else { throw TrustDeclined() }

      try await WorkspaceTrust.trust(folder)
    }
    asking[key] = question
    defer { asking[key] = nil }

    try await question.value
  }

  private static func ask(about folder: URL, in window: NSWindow?) async -> Bool {
    let found = commandFiles.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    var text = String(localized: .trustMessage)
    if !found.isEmpty { text += "\n\n" + found.joined(separator: "\n") }

    // The module name picks the shared question over this type's own `confirm`.
    return await TheseusUI.confirm(String(localized: .trustTitle(name: folder.lastPathComponent)), detail: text, confirm: String(localized: .trustConfirm), on: window)
  }
}
