import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What a session in an applet's folder launches with, input by input. Every applet runs `confined` today.
public struct AppletLaunchProfile: Equatable, Sendable {
  /// The only built-in tools the session has.
  public var tools: [String]
  /// The mode every launch runs in, which the conversation cannot pick; nil leaves the conversation's pick.
  public var permissionMode: PermissionMode?
  /// The settings files that load, from `user`, `project` and `local`: their allow and deny rules, hooks, env, plugins and skills.
  public var settingSources: [String]
  /// Whether the person's MCP servers and claude.ai connectors load beside the host's own servers.
  public var loadsServers: Bool
  /// Whether CLAUDE.md files outside the applet and auto memory load. The applet's own CLAUDE.md is in the prompt either way.
  public var loadsMemory: Bool

  public init(tools: [String], permissionMode: PermissionMode?, settingSources: [String], loadsServers: Bool, loadsMemory: Bool) {
    self.tools = tools
    self.permissionMode = permissionMode
    self.settingSources = settingSources
    self.loadsServers = loadsServers
    self.loadsMemory = loadsMemory
  }

  /// File tools only, in `acceptEdits`, with none of the person's settings, servers or memory.
  public static let confined = AppletLaunchProfile(tools: ["Read", "Write", "Edit", "Glob", "Grep", "AskUserQuestion"], permissionMode: .acceptEdits, settingSources: [], loadsServers: false, loadsMemory: false)
}

/// The one place a launch in an applet's folder is narrowed: to its profile, with no added folders, and the guide plus the applet's
/// `CLAUDE.md` as its system prompt addition.
public enum AppletConfinement {
  /// Applies `profile` to `options`, reading `CLAUDE.md` from `folder` now.
  public static func apply(_ profile: AppletLaunchProfile, to options: inout SessionOptions, folder: URL, guide: String) {
    options.settingSources = profile.settingSources
    options.strictMcpConfig = !profile.loadsServers

    if !profile.loadsServers { options.environment["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false" }

    if !profile.loadsMemory { options.environment.merge(["CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]) { _, confined in confined } }

    options.tools = profile.tools
    options.restricted = true

    if let mode = profile.permissionMode { options.permissionMode = mode }

    options.noSessionPersistence = false
    options.includePartialMessages = true
    options.additionalDirectories = []
    options.extraArguments = withoutAddedDirectories(options.extraArguments)
    options.appendSystemPrompt = [guide, instructions(in: folder)].compactMap { $0 }.joined(separator: "\n\n")
  }

  /// The hook for `Workspace.confinement`: a folder inside the library launches with the profile `profile` gives it, any other folder
  /// as it is.
  public static func hook(guide: String, profile: @escaping @MainActor (URL) -> AppletLaunchProfile) -> @MainActor (URL) -> ((inout SessionOptions) -> Void)? {
    { folder in
      guard LocalArtifacts.isInLibrary(folder) else { return nil }

      let chosen = profile(folder)

      return { apply(chosen, to: &$0, folder: folder, guide: guide) }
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

extension SessionScope {
  /// The agent's sessions: those run in an applet in the Dock.
  public static let dockedApplets = SessionScope(includes: { AppletBundle.isDocked($0) }, searches: { $0.hasPrefix(libraryFolderName) })
  /// Theseus's: every session run outside the applet library. No Theseus session starts in the library.
  public static let outsideLibrary = SessionScope(includes: { !LocalArtifacts.isInLibrary($0) }, searches: { !$0.hasPrefix(libraryFolderName) })
  /// How the name of every projects folder's folder for a session in the library starts.
  static let libraryFolderName = ClaudePaths.projectFolderName(for: LocalArtifacts.library.standardizedFileURL.path + "/")
}
