import ClaudeEngine
import Foundation

extension UserScope {
  /// What a hidden `claude` in an empty folder has answered so far: `initialize`, the `get_context_usage` summary and the
  /// `mcp_status` reply's `mcpServers`, each as it arrived.
  public struct Probe: Sendable {
    public var initialize: InitializeInfo?
    public var contextUsage: JSONValue?
    public var servers: JSONValue?
    /// Why the probe did not start or stopped early.
    public var failure: String?
    /// The probe has stopped, so a server still pending stays pending.
    public var isFinished = false

    public init() {}
  }

  /// What a new conversation holds before its first prompt.
  public struct Baseline: Sendable, Equatable {
    public let categories: [Category]
    public let totalTokens: Int
    public let maxTokens: Int
    public let model: String

    public struct Category: Sendable, Equatable {
      /// Such as `system_prompt`, `memory_files` or `mcp_tools`.
      public let id: String
      /// The CLI's own name, for an id this app does not know.
      public let name: String
      public let tokens: Int
      /// `used`, `deferred`, `buffer` or `free`.
      public let kind: String
    }
  }

  /// The rows with the probe's status, tools and tokens filled in, the rows only the probe knows (claude.ai connectors, built-in
  /// skills and subagents, instruction files disk did not list) added, and the probe checks run.
  public func merging(_ probe: Probe) -> UserScope {
    var scope = self
    let usage = probe.contextUsage

    if let usage, let categories = usage["categories"]?.array {
      scope.baseline = Baseline(categories: categories.compactMap { category in
        guard let id = category["id"]?.string, let tokens = category["tokens"]?.int else { return nil }

        return Baseline.Category(id: id, name: category["name"]?.string ?? id, tokens: tokens, kind: category["kind"]?.string ?? "")
      }, totalTokens: usage["totalTokens"]?.int ?? 0, maxTokens: usage["maxTokens"]?.int ?? 0, model: usage["model"]?.string ?? "")
      scope.mergeInstructions(usage["memoryFiles"]?.array ?? [])
      scope.mergeSkills(usage["skills"]?["skillFrontmatter"]?.array ?? [], commands: probe.initialize?.commands ?? [])
    }

    if let agents = probe.initialize?.agents {
      let known = Set(subagents.map(\.name))
      scope.subagents += agents.filter { !known.contains($0.name) }.map { Subagent(name: $0.name, summary: $0.description, model: $0.model ?? "", source: .builtIn, file: nil, modified: nil) }
      scope.subagents.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    scope.mergeServers(probe.servers?.array, usage: usage)
    scope.checks = checks.filter { ![.claudeStarts, .signedIn, .connected, .authenticated].contains($0.id) } + Self.probeChecks(probe, servers: scope.servers)
    return scope
  }

  /// Each instruction file's tokens by its path, and a row for a file the CLI loads that disk did not list.
  private mutating func mergeInstructions(_ files: [JSONValue]) {
    var tokens: [String: Int] = [:]

    for file in files {
      guard let path = file["path"]?.string else { continue }

      tokens[Self.key(path), default: 0] += file["tokens"]?.int ?? 0
    }

    let listed = Set(instructions.map { Self.key($0.file.path) })

    for index in instructions.indices { instructions[index].tokens = tokens[Self.key(instructions[index].file.path)] }

    for file in files {
      guard let path = file["path"]?.string, !listed.contains(Self.key(path)) else { continue }

      let url = URL(filePath: path)
      let facts = fileFacts(url)
      instructions.append(Instruction(name: (path as NSString).abbreviatingWithTildeInPath, source: file["type"]?.string == "Managed" ? .managed : .personal, file: url, size: facts.size, modified: facts.modified, tokens: file["tokens"]?.int))
    }
  }

  /// Each skill's tokens, matched by file and else by name, and a row for each built-in skill. A skill missing from the reply cannot
  /// be loaded by Claude itself and keeps no tokens.
  private mutating func mergeSkills(_ entries: [JSONValue], commands: [SlashCommand]) {
    var byPath: [String: Int] = [:]
    var byName: [String: Int] = [:]
    var builtIn: [Skill] = []
    let summaries = Dictionary(commands.map { ($0.name, $0.description) }) { first, _ in first }

    for entry in entries {
      guard let name = entry["name"]?.string, let tokens = entry["tokens"]?.int else { continue }

      if entry["source"]?.string == "built-in" {
        builtIn.append(Skill(name: name, summary: summaries[name] ?? "", source: .builtIn, file: nil, isCommand: false, uses: 0, lastUsed: nil, modified: nil, tokens: tokens))
        continue
      }

      byName[name] = tokens
      if let path = entry["path"]?.string { byPath[Self.key(path)] = tokens }
    }

    for index in skills.indices where !skills[index].isCommand {
      let skill = skills[index]
      skills[index].tokens = skill.file.flatMap { byPath[Self.key($0.path)] } ?? byName[skill.name]
    }

    let known = Set(skills.map(\.name))
    skills += builtIn.filter { !known.contains($0.name) }
    skills.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  /// Each server's status, tools and tokens, and a row for each claude.ai connector. `servers` is nil until `mcp_status` answers.
  private mutating func mergeServers(_ statuses: [JSONValue]?, usage: JSONValue?) {
    var loaded: [String: Int] = [:]
    var deferred: [String: Int] = [:]

    for tool in usage?["mcpTools"]?.array ?? [] {
      guard let server = tool["serverName"]?.string else { continue }

      if tool["isLoaded"]?.bool == true {
        loaded[Self.serverKey(server), default: 0] += tool["tokens"]?.int ?? 0
      } else {
        deferred[Self.serverKey(server), default: 0] += tool["tokens"]?.int ?? 0
      }
    }

    for entry in usage?["mcpInstructions"]?.array ?? [] {
      guard let server = entry["serverName"]?.string else { continue }

      loaded[Self.serverKey(server), default: 0] += entry["tokens"]?.int ?? 0
    }

    var unmatched = statuses ?? []

    for index in servers.indices {
      let server = servers[index]
      // The CLI names a plugin's server `plugin:<plugin>:<server>`.
      let names: Set<String> = if case .plugin(let plugin) = server.source { [server.name, "plugin:\(plugin):\(server.name)"] } else { [server.name] }
      let match = unmatched.firstIndex { status in status["name"]?.string.map(names.contains) ?? false && (server.source != .personal || status["scope"]?.string == "user") }
      let name = match.flatMap { unmatched[$0]["name"]?.string } ?? server.name

      if let match {
        servers[index].fill(from: unmatched[match])
        unmatched.remove(at: match)
      }

      if usage != nil {
        servers[index].tokens = loaded[Self.serverKey(name)] ?? 0
        servers[index].deferredTokens = deferred[Self.serverKey(name)] ?? 0
      }
    }

    for status in unmatched where status["scope"]?.string == "claudeai" {
      guard let name = status["name"]?.string else { continue }

      var server = Server(name: name, source: .claudeAI, kind: .http, command: "", arguments: [], address: status["config"]?["url"]?.string ?? "", environmentKeys: [], headerKeys: [], definedIn: nil)
      server.fill(from: status)

      if usage != nil {
        server.tokens = loaded[Self.serverKey(name)] ?? 0
        server.deferredTokens = deferred[Self.serverKey(name)] ?? 0
      }

      servers.append(server)
    }

    servers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  /// A path as the CLI and disk both spell it, with links resolved.
  private static func key(_ path: String) -> String { URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path }

  /// `mcpTools` writes `claude.ai Claude Docs` as `claude_ai_Claude_Docs`; this spells every server name that way.
  static func serverKey(_ name: String) -> String { String(name.map { $0.isLetter || $0.isNumber ? $0 : "_" }) }
}

extension UserScope.Server {
  mutating func fill(from status: JSONValue) {
    self.status = status["status"]?.string
    error = status["error"]?.string
    tools = status["tools"]?.array?.compactMap { tool in tool["name"]?.string.map { Tool(name: $0, summary: tool["description"]?.string ?? "") } }
  }
}
