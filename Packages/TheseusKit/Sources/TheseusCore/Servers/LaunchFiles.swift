import Foundation

/// A project's .claude/launch.json, read as the desktop app reads it, and its .vscode/tasks.json, read as VS Code reads it.
public struct LaunchFiles: Sendable {
  public struct Configuration: Decodable, Equatable {
    public var name: String
    public var runtimeExecutable: String?
    public var runtimeArgs: [String]?
    /// A script run with node, in place of `runtimeExecutable`.
    public var program: String?
    public var args: [String]?
    public var port: Int?
    /// Where the server answers, when that is not `http://localhost:<port>`. A configuration with only this attaches to a server someone else runs.
    public var url: String?
    /// Relative to the project; `${workspaceFolder}` is the project.
    public var cwd: String?
    public var env: [String: String]?
    /// When `port` is taken: false fails, anything else takes a free port and follows the address the server prints. `PORT` tells the
    /// server the port it gets either way.
    public var autoPort: Bool?

    public var command: [String]? {
      if let runtimeExecutable { return [runtimeExecutable] + (runtimeArgs ?? []) }

      return program.map { ["node", $0] + (args ?? []) }
    }

    /// The page it serves, `http://localhost:3000` when it names neither.
    public var address: String { url ?? "http://localhost:\(port ?? 3000)" }

    public func directory(in project: URL) -> URL { LaunchFiles.directory(cwd, in: project) }
  }

  private struct LaunchFile: Decodable {
    var configurations: [Configuration]
  }

  public let project: URL

  public init(_ project: URL) { self.project = project }

  public var launchFile: URL { project.appending(path: ".claude/launch.json") }
  public var tasksFile: URL { project.appending(path: ".vscode/tasks.json") }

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
