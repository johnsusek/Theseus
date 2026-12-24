import Foundation

/// The parts of VS Code's tasks.json (version 2.0.0) that run a command: shell, process and npm tasks, with their `osx` overrides.
/// Tasks with no command, such as ones that only list `dependsOn`, are left out.
private struct TasksFile: Decodable {
  struct Argument: Decodable {
    var value: String

    /// A plain string, or `{"value": ..., "quoting": ...}`.
    init(from decoder: any Decoder) throws {
      do {
        value = try decoder.singleValueContainer().decode(String.self)
      } catch {
        value = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .value)
      }
    }

    private enum Key: CodingKey { case value }
  }

  struct Options: Decodable {
    var cwd: String?
    var env: [String: String]?
  }

  struct Platform: Decodable {
    var command: String?
    var args: [Argument]?
    var options: Options?
  }

  struct Entry: Decodable {
    var label: String?
    var type: String?
    var command: String?
    var args: [Argument]?
    var options: Options?
    var script: String?
    var path: String?
    var osx: Platform?
  }

  var tasks: [Entry]?
}

/// A task from tasks.json that runs a command, with its `osx` overrides applied.
public struct VSCodeTask: Equatable {
  /// The task's label, or `npm: <script>` for an npm task without one.
  public let name: String
  /// The command line: a process task's command and arguments, `npm run <script>`, or a shell task run with `zsh -c`.
  public let command: [String]
  /// The task's working folder as written, relative to the project.
  public let cwd: String?
  /// Variables added to the task's environment.
  public let env: [String: String]?

  /// The folder the command runs in: `cwd` resolved against `project`.
  public func directory(in project: URL) -> URL { LaunchFiles.directory(cwd, in: project) }
}

extension LaunchFiles {
  /// Reads tasks.json's tasks that run a command, allowing JSON5 comments; throws when the file is missing or does not decode.
  public func tasks() throws -> [VSCodeTask] {
    let entries: [TasksFile.Entry]

    do {
      let decoder = JSONDecoder()
      decoder.allowsJSON5 = true
      entries = try decoder.decode(TasksFile.self, from: Data(contentsOf: tasksFile)).tasks ?? []
    } catch {
      throw ToolFailure("\(tasksFile.path) could not be read: \(error.localizedDescription)")
    }

    return entries.compactMap { entry in
      let options = entry.osx?.options ?? entry.options
      let command = entry.osx?.command ?? entry.command
      let args = (entry.osx?.args ?? entry.args ?? []).map(\.value)
      var line: [String]?

      switch entry.type {
      case "process": line = command.map { [$0] + args }
      case "npm": line = entry.script.map { ["npm", "run", $0] }
      default: line = command.map { ["/bin/zsh", "-c", ([$0] + args.map(Self.shellQuoted)).joined(separator: " ")] }
      }

      guard let line, let name = entry.label ?? entry.script.map({ "npm: \($0)" }) else { return nil }

      return VSCodeTask(name: name, command: line, cwd: options?.cwd ?? entry.path, env: options?.env)
    }
  }

  /// As VS Code passes a shell task's arguments: as they are, unless the shell would split or expand them.
  private static func shellQuoted(_ argument: String) -> String {
    guard argument.isEmpty || argument.contains(/[^A-Za-z0-9_\-.\/=:@%+,]/) else { return argument }

    return "'" + argument.replacing("'", with: "'\\''") + "'"
  }
}
