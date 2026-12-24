import ClaudeEngine
import Foundation

/// What every session in an applet's folder launches with: file tools only, none of the person's settings, no MCP server but the host's
/// own, and the guide plus the applet's `CLAUDE.md` as its system prompt addition.
public enum AppletConfinement {
  /// The only built-in tools a confined session may use.
  public static let tools = ["Read", "Write", "Edit", "Glob", "Grep", "AskUserQuestion"]
  /// Variables that turn off claude.ai MCP servers, `CLAUDE.md` loading and auto memory.
  public static let environment = ["ENABLE_CLAUDEAI_MCP_SERVERS": "false", "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]

  /// Applies the confinement to `options`, reading `CLAUDE.md` from `folder` now.
  public static func apply(to options: inout SessionOptions, folder: URL, guide: String) {
    options.settingSources = []
    options.strictMcpConfig = true
    options.environment.merge(environment) { _, confined in confined }
    options.tools = tools
    options.restricted = true
    options.permissionMode = .acceptEdits
    options.noSessionPersistence = false
    options.includePartialMessages = true
    options.additionalDirectories = []
    options.extraArguments = withoutAddedDirectories(options.extraArguments)
    options.appendSystemPrompt = [guide, instructions(in: folder)].compactMap { $0 }.joined(separator: "\n\n")
  }

  /// The hook for `Workspace.confinement`: the confinement for a folder inside the library, nil for any other.
  public static func hook(guide: String) -> @MainActor (URL) -> ((inout SessionOptions) -> Void)? {
    { folder in
      guard LocalArtifacts.isInLibrary(folder) else { return nil }

      return { apply(to: &$0, folder: folder, guide: guide) }
    }
  }

  private static func instructions(in folder: URL) -> String? {
    let file = folder.appending(path: "CLAUDE.md")
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }

    do {
      return try String(contentsOf: file, encoding: .utf8)
    } catch {
      log.error("CLAUDE.md not read in \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private static func withoutAddedDirectories(_ arguments: [String]) -> [String] {
    var kept: [String] = []
    var index = 0

    while index < arguments.count {
      if arguments[index] == "--add-dir" {
        index += 2
        continue
      }

      kept.append(arguments[index])
      index += 1
    }

    return kept
  }
}
