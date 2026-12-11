import AppKit
import ClaudeWorkspace

/// Asks before Claude starts in a folder the CLI has not trusted, because a project's settings can run commands (hooks, MCP servers,
/// a status line) as soon as the process starts. Conversations waiting on the same folder share one sheet.
@MainActor enum ProjectTrust {
  struct Declined: Error {}

  private static var trusted: Set<String> = []
  private static var asking: [String: Task<Bool, Never>] = [:]
  /// The files whose commands the CLI and Theseus run, which the sheet names when the folder has them.
  private static let commandFiles = [".claude/settings.json", ".claude/settings.local.json", ".mcp.json", ".claude/launch.json"]

  /// Returns once the folder is trusted, asking in `window` first if it is not, and throws `Declined` when the user cancels.
  static func ensure(_ folder: URL, in window: NSWindow?) async throws {
    let key = folder.standardizedFileURL.path
    guard !trusted.contains(key) else { return }

    if try WorkspaceTrust.isTrusted(folder) {
      trusted.insert(key)
      return
    }

    let question = asking[key] ?? Task { await ask(about: folder, in: window) }
    asking[key] = question
    let accepted = await question.value
    asking[key] = nil
    guard accepted else { throw Declined() }
    // Every conversation waiting on the sheet gets here; the first one writes the config.
    guard !trusted.contains(key) else { return }

    try WorkspaceTrust.trust(folder)
    trusted.insert(key)
  }

  private static func ask(about folder: URL, in window: NSWindow?) async -> Bool {
    let found = commandFiles.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    let alert = NSAlert()
    alert.messageText = String(localized: .trustTitle(name: folder.lastPathComponent))
    var text = String(localized: .trustMessage)
    if !found.isEmpty { text += "\n\n" + found.joined(separator: "\n") }

    alert.informativeText = text
    alert.addButton(withTitle: String(localized: .trustConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))

    guard let window else { return alert.runModal() == .alertFirstButtonReturn }

    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }
}
