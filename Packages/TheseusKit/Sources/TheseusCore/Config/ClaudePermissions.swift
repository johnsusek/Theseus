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

    /// Orders allow before ask before deny, the weakest first.
    public static func < (first: Behavior, second: Behavior) -> Bool { first.rawValue < second.rawValue }
  }

  /// One rule as the settings files give it: for every project when only the user's or the managed file has it, else for one project,
  /// with the user's and the managed file's behavior beside the project's own.
  public struct Permission: Sendable, Equatable, Identifiable {
    /// The project's path, or `~` for every project, and the rule together.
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

  /// One rule's behavior in each scope and the file it comes from. The managed scope can span several files, whose lists combine, so
  /// it takes the strongest behavior among them.
  private struct Levels {
    var behaviors: [Scope: Behavior] = [:]
    var files: [Scope: URL] = [:]

    mutating func add(_ behavior: Behavior, from file: SettingsFile) {
      guard behaviors[file.scope].map({ behavior > $0 }) ?? true else { return }

      behaviors[file.scope] = behavior
      files[file.scope] = file.url
    }

    func merging(_ other: Levels) -> Levels {
      Levels(behaviors: behaviors.merging(other.behaviors) { first, _ in first }, files: files.merging(other.files) { first, _ in first })
    }
  }

  /// Every rule in `files`. A rule in a project's shared or local file lists for that project; one only the user's or a managed file
  /// sets lists once for every project. A rule a file lists under more than one behavior takes the strongest there.
  public static func permissions(in files: [SettingsFile]) -> [Permission] {
    // The managed files merge in order, so the last one to set the key decides.
    let managedOnly = files.filter { $0.scope == .managed }.compactMap { $0.contents["allowManagedPermissionRulesOnly"] as? Bool }.last == true
    var global: [String: Levels] = [:]
    var projects: [URL] = []
    var local: [URL: [String: Levels]] = [:]

    for file in files {
      let rules = self.rules(in: file)

      guard let project = file.project else {
        for (rule, behavior) in rules { global[rule, default: Levels()].add(behavior, from: file) }

        continue
      }

      if !projects.contains(project) { projects.append(project) }

      for (rule, behavior) in rules { local[project, default: [:]][rule, default: Levels()].add(behavior, from: file) }
    }

    func permission(_ rule: String, project: URL?, levels: Levels) -> Permission {
      let applying = managedOnly ? levels.behaviors.filter { $0.key == .managed } : levels.behaviors
      return Permission(rule: rule, project: project, levels: levels.behaviors, files: levels.files, resolved: applying.values.max())
    }

    let shared = global.keys.sorted().map { permission($0, project: nil, levels: global[$0] ?? Levels()) }
    let own = projects.flatMap { project in
      let rules = local[project] ?? [:]

      return rules.keys.sorted().map { rule in permission(rule, project: project, levels: (global[rule] ?? Levels()).merging(rules[rule] ?? Levels())) }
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
