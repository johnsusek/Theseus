import Foundation

/// A skill a conversation in a project can use, joined from what Claude can load and what the user can type.
public struct Skill: Equatable, Sendable {
  /// Where a skill comes from, in the order the list shows them.
  public enum Group: Hashable, Comparable, Sendable {
    case project, personal, plugins, synced, builtIn
    /// A `source` the catalog does not know, titled with the raw string.
    case source(String)
    /// A skill only the user can run whose file was found nowhere.
    case other

    /// The heading lists of skills and commands show over the group.
    public var title: String {
      switch self {
      case .project: String(localized: .skillGroupProject)
      case .personal: String(localized: .skillGroupPersonal)
      case .plugins: String(localized: .skillGroupPlugins)
      case .synced: String(localized: .skillGroupSynced)
      case .builtIn: String(localized: .skillGroupBuiltIn)
      case .source(let raw): raw
      case .other: String(localized: .skillGroupOther)
      }
    }

    init(source: String) {
      switch source {
      case "projectSettings": self = .project
      case "userSettings": self = .personal
      case "plugin": self = .plugins
      case "syncedSkills": self = .synced
      case "built-in": self = .builtIn
      default: self = .source(source)
      }
    }
  }

  /// The full name, which is what gets sent, such as `typesafe:typesafe-ai`.
  public let name: String
  /// Where the skill comes from.
  public let group: Group
  /// The SKILL.md or command file; nil for a built-in or a skill found nowhere.
  public let file: URL?
  /// The frontmatter's description and `when_to_use`, else what the CLI reports.
  public let description: String
  /// The arguments it takes, such as `[file]`; empty when it takes none.
  public let argumentHint: String
  /// Other names it runs by.
  public let aliases: [String]
  /// The user can run it with a slash.
  public let userInvocable: Bool
  /// Claude can load it by itself.
  public let modelInvocable: Bool
  /// The names of the fields a start screen row shows for it, from the frontmatter's `arguments`, else from the argument hint.
  public let arguments: [String]
  /// Whether `arguments` came from the frontmatter's `arguments` field, which the CLI fills by position, so a value with spaces goes in quotes.
  public let namesArguments: Bool

  public var takesArguments: Bool { !arguments.isEmpty }
  /// The name after its last colon.
  public var title: String { name.split(separator: ":").last.map(String.init) ?? name }
  /// The symbol the Skills list, its command bookmarks and the start screen's Commands panel show.
  public static let symbol = "graduationcap"
}
