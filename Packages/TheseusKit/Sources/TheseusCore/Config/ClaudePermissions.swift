import Foundation

extension ClaudeConfig {
  /// What a permission rule does to a matching tool call. The CLI checks deny rules first, then ask, then allow, across every settings
  /// file, so the stronger behavior wins wherever it is set.
  public enum Behavior: Int, Sendable, Comparable, CaseIterable {
    case allow, ask, deny

    /// The key of the rule's list under `permissions`.
    public var key: String {
      switch self {
      case .allow: "allow"
      case .ask: "ask"
      case .deny: "deny"
      }
    }

    public static func < (first: Behavior, second: Behavior) -> Bool { first.rawValue < second.rawValue }
  }

  /// One rule as the settings files give it: for every project when only the user's or the managed file has it, else for one project,
  /// with the user's and the managed file's behavior beside the project's own.
  public struct Permission: Sendable, Equatable, Identifiable {
    public var id: String { "\(project?.path ?? "~")#\(rule)" }
    /// Such as `Bash(git push:*)`.
    public let rule: String
    /// Nil for a rule only the user's or the managed file sets.
    public let project: URL?
    /// The behavior each file gives the rule, by the file's scope.
    public let levels: [Scope: Behavior]
    /// The files behind `levels`.
    public let files: [Scope: URL]
    /// The strongest behavior in `levels`; nil when managed settings allow only their own rules and set none for this one.
    public let resolved: Behavior?

    /// The scopes whose file gives the resolved behavior, in the order the CLI ranks settings: managed, local, shared, user.
    public var sources: [Scope] { [Scope.managed, .local, .project, .user].filter { levels[$0] != nil && levels[$0] == resolved } }
  }

  /// Every rule in `files`. A rule in a project's shared or local file lists for that project; one only the user's or the managed file
  /// sets lists once for every project. A rule a file lists under more than one behavior takes the strongest there.
  public static func permissions(in files: [SettingsFile]) -> [Permission] {
    let managedOnly = files.first { $0.scope == .managed }?.contents["allowManagedPermissionRulesOnly"] as? Bool == true
    var global: [String: [Scope: Behavior]] = [:]
    var globalFiles: [Scope: URL] = [:]
    var projects: [URL] = []
    var local: [URL: [String: [Scope: Behavior]]] = [:]
    var localFiles: [URL: [Scope: URL]] = [:]

    for file in files {
      let rules = self.rules(in: file)

      guard let project = file.project else {
        for (rule, behavior) in rules { global[rule, default: [:]][file.scope] = behavior }

        if !rules.isEmpty { globalFiles[file.scope] = file.url }

        continue
      }

      if !projects.contains(project) { projects.append(project) }

      for (rule, behavior) in rules { local[project, default: [:]][rule, default: [:]][file.scope] = behavior }

      if !rules.isEmpty { localFiles[project, default: [:]][file.scope] = file.url }
    }

    func permission(_ rule: String, project: URL?, levels: [Scope: Behavior], files: [Scope: URL]) -> Permission {
      let applying = managedOnly ? levels.filter { $0.key == .managed } : levels
      return Permission(rule: rule, project: project, levels: levels, files: files.filter { levels[$0.key] != nil }, resolved: applying.values.max())
    }

    let shared = global.keys.sorted().map { permission($0, project: nil, levels: global[$0] ?? [:], files: globalFiles) }
    let own = projects.flatMap { project in
      let rules = local[project] ?? [:]

      return rules.keys.sorted().map { rule in
        let levels = (global[rule] ?? [:]).merging(rules[rule] ?? [:]) { first, _ in first }
        return permission(rule, project: project, levels: levels, files: globalFiles.merging(localFiles[project] ?? [:]) { first, _ in first })
      }
    }

    return shared + own
  }

  /// The file's rules under `permissions.allow`, `ask` and `deny`, each at the strongest behavior the file lists it under.
  private static func rules(in file: SettingsFile) -> [String: Behavior] {
    let lists = file.contents["permissions"] as? [String: Any] ?? [:]
    var rules: [String: Behavior] = [:]

    for behavior in Behavior.allCases {
      for rule in lists[behavior.key] as? [String] ?? [] { rules[rule] = max(rules[rule] ?? behavior, behavior) }
    }

    return rules
  }
}
