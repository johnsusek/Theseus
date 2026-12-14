import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusCore

/// What the Info list reads from the folder, git and the settings files, off the main thread.
struct ProjectFacts: Equatable {
  /// An enabled plugin, such as `typesafe@typesafe-ai`, and the settings file that turns it on.
  struct Plugin: Equatable {
    let id: String
    let settings: URL
  }

  var branch: String?
  var remote: String?
  var lastCommit: String?
  var plugins: [Plugin] = []

  /// `settings` lists the settings files from lowest to highest priority, so a later file's choice for a plugin wins.
  static func read(_ project: URL, settings: [URL]) async -> ProjectFacts {
    let git = URL(filePath: "/usr/bin/git")
    var facts = ProjectFacts()

    // Each git command fails in a folder that is not a repository, and the remote also without an origin.
    do { facts.branch = try await runCommand(git, ["rev-parse", "--abbrev-ref", "HEAD"], in: project).trimmed } catch {}
    do { facts.remote = try await runCommand(git, ["remote", "get-url", "origin"], in: project).trimmed } catch {}
    do { facts.lastCommit = try await runCommand(git, ["log", "-1", "--format=%s (%cr)"], in: project).trimmed } catch {}

    var enabledIn: [String: URL] = [:]

    for file in settings {
      let json: Any

      do {
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
      } catch CocoaError.fileReadNoSuchFile {
        continue
      } catch {
        log.error("Could not read the settings file \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        continue
      }

      guard let plugins = (json as? [String: Any])?["enabledPlugins"] as? [String: Any] else { continue }

      for (id, isOn) in plugins { enabledIn[id] = isOn as? Bool == true ? file : nil }
    }

    facts.plugins = enabledIn.sorted { $0.key < $1.key }.map { Plugin(id: $0.key, settings: $0.value) }
    return facts
  }
}

/// What the Info list asks a running session: the instruction files and skills in its context, its commands, subagents, MCP servers,
/// hooks and permission rules.
struct SessionFacts: Equatable {
  struct Skill: Equatable {
    let name: String
    /// Its SKILL.md; nil for a skill built into the CLI.
    let path: String?
  }

  var instructions: [String]
  var skills: [Skill]
  var commands: [SlashCommand]
  var agents: [InitializeInfo.Agent]
  var servers: [McpServerStatus]
  var hooks: [HooksListing.Hook]
  var permissions: PermissionRules

  @MainActor
  static func read(_ live: LiveSession) async throws -> SessionFacts {
    let engine = live.engine
    // The engine's typed context usage leaves out the files and skills, so this reads the reply itself.
    async let context = engine.request("get_context_usage")
    async let servers = engine.mcpStatus()
    async let hooks = engine.hooks()
    async let permissions = engine.permissionRules()
    let skills = (try await context["skills"]?["skillFrontmatter"]?.array ?? []).compactMap { skill in skill["name"]?.string.map { Skill(name: $0, path: skill["path"]?.string) } }
    let skillNames = Set(skills.map(\.name))
    return SessionFacts(
      instructions: (try await context["memoryFiles"]?.array ?? []).compactMap { $0["path"]?.string },
      skills: skills,
      commands: await engine.commands.filter { !skillNames.contains($0.name) },
      agents: live.initializeInfo?.agents ?? [],
      servers: try await servers,
      hooks: try await hooks.hooks,
      permissions: try await permissions
    )
  }
}

private extension String {
  /// Nil for empty output, so a missing remote or an empty repository shows as none.
  var trimmed: String? {
    let line = trimmingCharacters(in: .whitespacesAndNewlines)
    return line.isEmpty ? nil : line
  }
}
