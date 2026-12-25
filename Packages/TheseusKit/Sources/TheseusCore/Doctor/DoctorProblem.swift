import Foundation

/// Something wrong in Claude's setup that Doctor found, in the user's own files or in one project's. Checks that pass leave nothing.
public struct DoctorProblem: Sendable, Equatable, Identifiable {
  /// In the order the table lists them within errors and within warnings.
  public enum Kind: String, Sendable, CaseIterable {
    case claudeMissing, settingsUnreadable, stateUnreadable, pluginListUnreadable, mcpConfigUnreadable, launchUnreadable
    case serverCommandMissing, launchCommandMissing, pluginNotInstalled, pluginMissing
    case brokenLink, skillFileMissing, frontmatterUnclosed, agentIncomplete, sharedName
    case claudeDuplicate, importMissing, memoryLinkMissing, serverNeedsSignIn, skillUnused

    /// An error keeps something from loading or running; a warning is advice.
    public var isError: Bool { ![.claudeDuplicate, .importMissing, .memoryLinkMissing, .serverNeedsSignIn, .skillUnused].contains(self) }
  }

  /// What kind of thing the problem is about.
  public enum Area: Sendable {
    case installation, settings, skills, agents, plugins, mcpServers, servers, instructions, memories
  }

  /// What went wrong, in more detail than the kind says.
  public enum Reason: Sendable, Equatable {
    /// Shown as it is: a parser's message, a path, a command.
    case text(String)
    /// Foundation reads JSON with a comma before `]` or `}`, but the CLI does not.
    case trailingComma(line: Int)
    /// The file parses but its top level is not a JSON object.
    case notObject
  }

  /// What is wrong.
  public let kind: Kind
  /// What kind of thing it is about.
  public let area: Area
  /// The file, skill, plugin or server it is about, as the table names it.
  public let item: String
  /// Nil for the user's own setup, which every project shares.
  public let project: URL?
  /// The file to fix.
  public let file: URL?
  /// More detail on what went wrong, when there is any.
  public let reason: Reason?
  /// What the detail shows under the explanation: the file, or the entry or listing behind the problem.
  public let text: String?

  public init(_ kind: Kind, _ area: Area, item: String, project: URL? = nil, file: URL? = nil, reason: Reason? = nil, text: String? = nil) {
    self.kind = kind
    self.area = area
    self.item = item
    self.project = project
    self.file = file
    self.reason = reason
    self.text = text
  }

  /// The kind, project, file, item and reason together.
  public var id: String { [kind.rawValue, project?.path ?? "~", file?.path ?? "", item, reason.map { "\($0)" } ?? ""].joined(separator: "|") }
}
