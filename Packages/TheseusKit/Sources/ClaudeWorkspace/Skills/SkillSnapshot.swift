import ClaudeEngine
import CryptoKit
import Foundation
import TheseusStorage

/// What the CLI last reported about a project's skills, saved so a window with no process running still lists them.
public struct SkillSnapshot: Codable, Equatable, Sendable {
  /// An `initialize` or `commands_changed` entry, trimmed to the fields the catalog uses.
  public struct Command: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let argumentHint: String
    public let aliases: [String]
    public let builtin: Bool

    public init(name: String, description: String, argumentHint: String = "", aliases: [String] = [], builtin: Bool = false) {
      self.name = name
      self.description = description
      self.argumentHint = argumentHint
      self.aliases = aliases
      self.builtin = builtin
    }

    public init(_ command: SlashCommand) { self.init(name: command.name, description: command.description, argumentHint: command.argumentHint, aliases: command.aliases ?? [], builtin: command.builtin ?? false) }
  }

  /// Skills Claude can load by itself, from `get_context_usage`.
  public var loadable: [ContextUsage.Skill]
  /// Everything the user can type after a slash.
  public var commands: [Command]

  public init(loadable: [ContextUsage.Skill], commands: [Command]) {
    self.loadable = loadable
    self.commands = commands
  }

  public static let folder = AppPaths.support.appending(path: "Skills", directoryHint: .isDirectory)

  /// One file per project, named for a hash of its path so paths that differ only in punctuation keep separate files.
  public static func file(for project: URL, in folder: URL = folder) -> URL {
    let hash = SHA256.hash(data: Data(project.standardizedFileURL.path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    return folder.appending(path: "\(hash).json")
  }

  public static func load(for project: URL, in folder: URL = folder) -> SkillSnapshot? {
    let url = file(for: project, in: folder)

    do {
      return try StoreFile(url).read()
    } catch {
      log.error("Could not read the skills snapshot \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Replaces the snapshot whatever it held, readable or not, since the CLI reports it again on its next start.
  public func save(for project: URL, in folder: URL = folder) {
    let url = Self.file(for: project, in: folder)

    do {
      try StoreFile(url).write(self)
    } catch {
      log.error("Could not save the skills snapshot \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
