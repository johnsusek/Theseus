import Foundation

/// Which of several same-named items the CLI uses. A user or managed item applies in every project; a project or local item only in its
/// own, where it competes with the global ones.
extension ClaudeConfig {
  /// An item that shares its name with others. A lower `rank` wins.
  public struct Contender: Sendable, Equatable {
    /// The item's own id, such as a skill file's path.
    public let id: String
    /// The name items compete for.
    public let name: String
    /// Nil for an item every project shares.
    public let project: URL?
    /// Where the CLI ranks it among items of its name, lowest first.
    public let rank: Int

    public init(id: String, name: String, project: URL?, rank: Int) {
      self.id = id
      self.name = name
      self.project = project
      self.rank = rank
    }
  }

  /// How an item loses: everywhere it applies, to `winner`, or, for a global item, only in `projects`, where project items win.
  public enum Override: Sendable, Equatable {
    /// The item never applies, because the item with id `winner` beats it.
    case everywhere(winner: String)
    /// A global item that loses only in these projects.
    case inProjects([URL])
  }

  /// The items that lose to another of their name, by id; items that win everywhere are left out.
  public static func overrides(_ contenders: [Contender]) -> [String: Override] {
    var found: [String: Override] = [:]

    for group in Dictionary(grouping: contenders, by: \.name).values where group.count > 1 {
      let global = group.filter { $0.project == nil }
      let best = { (items: [Contender]) in items.min { $0.rank < $1.rank } }

      for item in group {
        guard let project = item.project else {
          // A global item loses everywhere to a stronger global one, else only in the projects whose own items beat it.
          if let winner = best(global), winner.id != item.id, winner.rank < item.rank {
            found[item.id] = .everywhere(winner: winner.id)
            continue
          }

          let projects = Set(group.compactMap(\.project)).filter { project in
            best(group.filter { $0.project == project } + global).map { $0.id != item.id && $0.rank < item.rank } == true
          }

          if !projects.isEmpty { found[item.id] = .inProjects(projects.sorted { $0.path < $1.path }) }

          continue
        }

        guard let winner = best(group.filter { $0.project == nil || $0.project == project }), winner.id != item.id, winner.rank < item.rank else { continue }

        found[item.id] = .everywhere(winner: winner.id)
      }
    }

    return found
  }

  /// Skills by the CLI's order, managed over user over project, and at one scope a skill over a command of its name. claude.ai's
  /// synced skills keep a namespace of their own.
  public static func contenders(skills: [File]) -> [Contender] {
    let order: [Scope] = [.managed, .user, .project]

    return skills.compactMap { skill in
      guard let index = order.firstIndex(of: skill.scope) else { return nil }

      let isCommand = skill.url.lastPathComponent != "SKILL.md"
      return Contender(id: skill.id, name: skill.name, project: skill.project, rank: index * 2 + (isCommand ? 1 : 0))
    }
  }

  /// Subagents by the CLI's order: managed, then project, then user.
  public static func contenders(agents: [File]) -> [Contender] {
    let order: [Scope] = [.managed, .project, .user]
    return agents.compactMap { agent in order.firstIndex(of: agent.scope).map { Contender(id: agent.id, name: agent.name, project: agent.project, rank: $0) } }
  }

  /// MCP servers by the CLI's order: local, then project, then user.
  public static func contenders(servers: [Server]) -> [Contender] {
    let order: [Scope] = [.local, .project, .user]
    return servers.compactMap { server in order.firstIndex(of: server.scope).map { Contender(id: server.id, name: server.name, project: server.project, rank: $0) } }
  }

  /// A plugin installed at several scopes, whose switch the strongest file holds: managed, then local, then project, then user.
  public static func contenders(plugins: [Plugin]) -> [Contender] {
    let order: [Scope] = [.managed, .local, .project, .user]
    return plugins.compactMap { plugin in order.firstIndex(of: plugin.scope).map { Contender(id: plugin.id, name: pluginKey(plugin), project: plugin.project, rank: $0) } }
  }
}
