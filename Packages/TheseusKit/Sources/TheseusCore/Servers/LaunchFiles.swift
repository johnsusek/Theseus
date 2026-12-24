import Foundation

/// A project's .claude/launch.json, read as the desktop app reads it, and its .vscode/tasks.json, read as VS Code reads it.
public struct LaunchFiles: Sendable {
  /// One entry of launch.json's `configurations`.
  public struct Configuration: Decodable, Equatable {
    /// The name `preview_start` and the Servers menu use.
    public var name: String
    /// The command to run, looked up on the login shell's PATH.
    public var runtimeExecutable: String?
    /// The arguments after `runtimeExecutable`.
    public var runtimeArgs: [String]?
    /// A script run with node, in place of `runtimeExecutable`.
    public var program: String?
    /// The arguments after `program`.
    public var args: [String]?
    /// The port the server listens on.
    public var port: Int?
    /// Where the server answers, when that is not `http://localhost:<port>`. A configuration with only this attaches to a server someone else runs.
    public var url: String?
    /// Relative to the project; `${workspaceFolder}` is the project.
    public var cwd: String?
    /// Variables added to the command's environment.
    public var env: [String: String]?
    /// When `port` is taken: false fails, anything else takes a free port and follows the address the server prints. `PORT` tells the
    /// server the port it gets either way.
    public var autoPort: Bool?

    /// The command line to run: `runtimeExecutable` with its arguments, else `program` under node; nil when neither is set, as for a
    /// configuration that only attaches.
    public var command: [String]? {
      if let runtimeExecutable { return [runtimeExecutable] + (runtimeArgs ?? []) }

      return program.map { ["node", $0] + (args ?? []) }
    }

    /// The page it serves, `http://localhost:3000` when it names neither.
    public var address: String { url ?? "http://localhost:\(port ?? 3000)" }

    /// The folder the command runs in: `cwd` resolved against `project`.
    public func directory(in project: URL) -> URL { LaunchFiles.directory(cwd, in: project) }
  }

  private struct LaunchFile: Decodable {
    var configurations: [Configuration]
  }

  /// The project folder.
  public let project: URL

  /// Points at the launch files of the project folder `project`.
  public init(_ project: URL) { self.project = project }

  /// The project's `.claude/launch.json`.
  public var launchFile: URL { project.appending(path: ".claude/launch.json") }
  /// The project's `.vscode/tasks.json`.
  public var tasksFile: URL { project.appending(path: ".vscode/tasks.json") }

  /// Reads launch.json's configurations, allowing JSON5 comments. Throws a failure that tells Claude how to write the file when it
  /// is missing.
  public func configurations() throws -> [Configuration] {
    let data: Data

    do {
      data = try Data(contentsOf: launchFile)
    } catch CocoaError.fileReadNoSuchFile {
      throw ToolFailure("\(launchFile.path) does not exist. Write it as {\"version\": \"0.0.1\", \"configurations\": [{\"name\": \"dev\", \"runtimeExecutable\": \"npm\", \"runtimeArgs\": [\"run\", \"dev\"], \"port\": 5173}]}, then call preview_start with the name.")
    } catch {
      throw ToolFailure("\(launchFile.path) could not be read: \(error.localizedDescription)")
    }

    do {
      let decoder = JSONDecoder()
      // The desktop app takes comments in the file.
      decoder.allowsJSON5 = true
      return try decoder.decode(LaunchFile.self, from: data).configurations
    } catch {
      throw ToolFailure("\(launchFile.path) could not be read: \(error.localizedDescription)")
    }
  }

  /// Where a configuration's or task's command runs: `cwd` relative to the project, with `${workspaceFolder}` standing for it.
  static func directory(_ cwd: String?, in project: URL) -> URL {
    let path = cwd?.replacing("${workspaceFolder}", with: project.path)
    let directory = path.map { $0.hasPrefix("/") ? URL(filePath: $0) : project.appending(path: $0) } ?? project
    return directory.resolvingSymlinksInPath().standardizedFileURL
  }
}
