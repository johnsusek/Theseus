import Foundation

/// The parts of VS Code's tasks.json (version 2.0.0) that run a command: shell, process and npm tasks, with their `osx` overrides.
/// Tasks with no command, such as ones that only list `dependsOn`, are left out.
private struct TasksFile: Decodable {
  struct Argument: Decodable {
    var value: String

    /// A plain string, or `{"value": ..., "quoting": ...}`.
    init(from decoder: any Decoder) throws {
      if let plain = try? decoder.singleValueContainer().decode(String.self) {
        value = plain
        return
      }

      value = try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .value)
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

public struct VSCodeTask: Equatable {
  public let name: String
  public let command: [String]
  public let cwd: String?
  public let env: [String: String]?

  public func directory(in project: URL) -> URL { PreviewServers.commandDirectory(cwd, in: project) }
}

extension PreviewServers {
  public static func tasks(in project: URL) throws -> [VSCodeTask] {
    let file = tasksFile(in: project)
    let entries: [TasksFile.Entry]

    do {
      let decoder = JSONDecoder()
      decoder.allowsJSON5 = true
      entries = try decoder.decode(TasksFile.self, from: Data(contentsOf: file)).tasks ?? []
    } catch {
      throw ToolFailure("\(file.path) could not be read: \(error.localizedDescription)")
    }

    return entries.compactMap { entry in
      let options = entry.osx?.options ?? entry.options
      let command = entry.osx?.command ?? entry.command
      let args = (entry.osx?.args ?? entry.args ?? []).map(\.value)
      var line: [String]?

      switch entry.type {
      case "process": line = command.map { [$0] + args }
      case "npm": line = entry.script.map { ["npm", "run", $0] }
      default: line = command.map { ["/bin/zsh", "-c", ([$0] + args.map(shellQuoted)).joined(separator: " ")] }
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
