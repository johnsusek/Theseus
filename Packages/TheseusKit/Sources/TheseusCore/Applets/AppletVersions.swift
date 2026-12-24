import Foundation
import Subprocess
import System

/// An applet folder's versions: commits in `history.git` beside the folder, which is the commits' work tree. The git directory sits outside
/// the folder, so nothing the applet or its Claude writes can plant a hook or a config in it.
public struct AppletVersions: Sendable {
  /// One saved version: a commit in `history.git`.
  public struct Version: Equatable, Sendable {
    /// The commit's hash.
    public var id: String
    /// When the commit was made.
    public var date: Date
    /// The commit's message, without its prompt line.
    public var message: String
    /// The message uuid of the prompt whose turn made this version.
    public var prompt: String?
  }

  /// A version as File > Revert To lists it: its message with its date under it, or the date alone when it has no message.
  public struct MenuEntry: Equatable, Sendable {
    /// The version's commit hash.
    public var id: String
    /// The menu item's title.
    public var title: String
    /// The date under the title, nil when the title is the date.
    public var subtitle: String?
  }

  /// The folder paths no version holds, written to the git directory's exclude list.
  public static let excluded = ["attachments/", ".previews/"]
  /// How many of the newest versions File > Revert To lists.
  public static let menuLimit = 30
  /// The message of a version saved for edits made outside a turn: by the applet, by hand, or before the applet quit.
  public static var editsMessage: String { String(localized: .appletVersionEdits) }
  static let timeLimit: Duration = .seconds(60)
  static let separators = (field: "\u{1f}", record: "\u{1e}")

  /// The applet's folder, the commits' work tree.
  public let folder: URL
  /// `history.git` beside the folder.
  public let gitDirectory: URL

  /// Points at the versions of `folder`; nothing is created until a call needs it.
  public init(folder: URL) {
    self.folder = folder
    gitDirectory = folder.deletingLastPathComponent().appending(path: "history.git", directoryHint: .isDirectory)
  }

  /// Creates `history.git` and its exclude list when they are missing.
  public func initialize() async throws {
    guard !FileManager.default.fileExists(atPath: gitDirectory.appending(path: "HEAD").path) else { return }

    _ = try await git(["init", "-q", "--initial-branch=main"])

    let info = gitDirectory.appending(path: "info", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
    try Data((Self.excluded.joined(separator: "\n") + "\n").utf8).write(to: info.appending(path: "exclude"), options: .atomic)
  }

  /// Saves the folder as a version when it differs from the last one, and returns it; nil when nothing changed.
  @discardableResult
  public func commit(_ message: String, prompt: String? = nil) async throws -> Version? {
    try await initialize()
    _ = try await git(["add", "--all"])

    guard try await git(["diff", "--cached", "--quiet"], accepting: [1]).status == 1 else { return nil }

    let text = prompt.map { "\(message)\n\nPrompt: \($0)" } ?? message
    _ = try await git(["commit", "-q", "--no-verify", "--allow-empty-message", "-m", text])

    return try await list(limit: 1).first
  }

  /// The newest `limit` versions, newest first.
  public func list(limit: Int? = nil) async throws -> [Version] {
    guard FileManager.default.fileExists(atPath: gitDirectory.appending(path: "HEAD").path) else { return [] }
    guard try await git(["rev-parse", "--verify", "-q", "HEAD"], accepting: [1]).status == 0 else { return [] }

    let format = ["%H", "%cI", "%s", "%(trailers:key=Prompt,valueonly,separator=)"].joined(separator: Self.separators.field) + Self.separators.record
    let output = try await git(["log", "--format=\(format)"] + (limit.map { ["--max-count=\($0)"] } ?? [])).output
    let formatter = ISO8601DateFormatter()

    return output.components(separatedBy: Self.separators.record).compactMap { record in
      let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: Self.separators.field)

      guard fields.count == 4, let date = formatter.date(from: fields[1]) else { return nil }

      let prompt = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
      return Version(id: fields[0], date: date, message: fields[2], prompt: prompt.isEmpty ? nil : prompt)
    }
  }

  /// The version the folder had before the turn of the oldest of `prompts`, message uuids, that saved one. A turn that changed nothing
  /// saved no version, so an edited prompt names its own turn and every later one, and the first that changed something decides.
  public func version(before prompts: Set<String>) async throws -> Version? {
    let versions = try await list()

    guard let last = versions.lastIndex(where: { $0.prompt.map(prompts.contains) == true }), versions.indices.contains(last + 1) else { return nil }

    return versions[last + 1]
  }

  /// Saves the current state, then makes the folder's tracked files match version `id`, removing tracked files it lacks. Excluded folders
  /// stay as they are.
  public func restore(_ id: String) async throws {
    guard id.count == 40, id.allSatisfy(\.isHexDigit) else { throw ToolFailure("\(id) is not a version.") }

    try await commit(String(localized: .appletVersionBeforeRestore))
    _ = try await git(["rev-parse", "--verify", "-q", "\(id)^{commit}"])

    let wanted = Set(try await git(["ls-tree", "-r", "-z", "--name-only", id]).output.split(separator: "\0").map(String.init))
    let extra = try await git(["ls-files", "-z"]).output.split(separator: "\0").map(String.init).filter { !wanted.contains($0) }

    _ = try await git(["checkout", "-q", id, "--", "."])

    guard !extra.isEmpty else { return }

    _ = try await git(["rm", "-q", "-f", "--ignore-unmatch", "--pathspec-from-file=-", "--pathspec-file-nul"], input: Array(extra.joined(separator: "\0").utf8))
  }

  /// A turn's version message: the prompt's first line with text, up to 100 characters.
  public static func message(forPrompt prompt: String) -> String {
    let line = prompt.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    return String(line.prefix(100))
  }

  /// The newest `menuLimit` of `versions`, newest first, as File > Revert To lists them.
  public static func menuEntries(_ versions: [Version], date: (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }) -> [MenuEntry] {
    versions.prefix(menuLimit).map { version in
      let dated = date(version.date)

      if version.message.isEmpty { return MenuEntry(id: version.id, title: dated) }

      return MenuEntry(id: version.id, title: version.message, subtitle: dated)
    }
  }

  /// The hardened environment and flags: no system or global config, no hooks, no credential helper, never a prompt.
  static let environment: [Environment.Key: String] = [
    "PATH": "/usr/bin:/bin",
    "HOME": "/var/empty",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_ATTR_NOSYSTEM": "1",
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_AUTHOR_NAME": "Theseus",
    "GIT_AUTHOR_EMAIL": "theseus@localhost",
    "GIT_COMMITTER_NAME": "Theseus",
    "GIT_COMMITTER_EMAIL": "theseus@localhost"
  ]

  private func git(_ arguments: [String], input: [UInt8] = [], accepting: Set<Int32> = []) async throws -> (status: Int32, output: String) {
    let flags = ["-c", "core.hooksPath=/dev/null", "-c", "credential.helper=", "-c", "core.fsmonitor=false", "-c", "commit.gpgsign=false", "-c", "core.autocrlf=false",
                 "--literal-pathspecs", "--git-dir=\(gitDirectory.path)", "--work-tree=\(folder.path)"]

    let finished = try await withThrowingTaskGroup { group in
      group.addTask {
        try await Subprocess.run(.path("/usr/bin/git"), arguments: Arguments(flags + arguments), environment: .custom(Self.environment), workingDirectory: FilePath(folder.path), input: .array(input), output: .string(limit: 64 << 20), error: .string(limit: 1 << 16))
      }
      group.addTask {
        try await Task.sleep(for: Self.timeLimit)
        throw ToolFailure("git ran past \(Self.timeLimit.components.seconds) seconds and was stopped.")
      }

      defer { group.cancelAll() }

      return try await group.next()!
    }

    let status: Int32

    switch finished.terminationStatus {
    case .exited(let code): status = code
    default: status = -1
    }

    guard status == 0 || accepting.contains(status) else {
      let printed = finished.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
      throw ToolFailure(printed.isEmpty ? "git \(arguments.first ?? "") failed." : printed)
    }

    return (status, finished.standardOutput)
  }
}
