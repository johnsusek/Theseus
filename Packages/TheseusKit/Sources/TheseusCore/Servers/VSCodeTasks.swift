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

  /// What `${input:<id>}` asks for.
  struct Input: Decodable {
    var id: String
    var type: String?
    var description: String?
    var `default`: String?
    var password: Bool?
    var options: [TaskVariable.Option]?
  }

  var tasks: [Entry]?
  var inputs: [Input]?
}

/// A task from tasks.json that runs a command, with its `osx` overrides applied.
public struct VSCodeTask: Equatable {
  /// The task's label, or `npm: <script>` for an npm task without one.
  public let name: String
  /// The command and its arguments as written, or `npm run <script>`.
  let words: [String]
  /// Whether zsh reads the words, as for a shell task.
  let isShell: Bool
  /// The task's working folder as written, relative to the project.
  public let cwd: String?
  /// Variables added to the task's environment.
  public let env: [String: String]?
  /// The values to ask for before the task runs, in the order the task names them.
  public private(set) var variables: [TaskVariable] = []

  /// The command line: a process task's command and arguments, `npm run <script>`, or a shell task run with `zsh -c`.
  public var command: [String] {
    guard isShell else { return words }

    return ["/bin/zsh", "-c", (words.prefix(1) + words.dropFirst().map(Self.shellQuoted)).joined(separator: " ")]
  }

  /// The folder the command runs in: `cwd` resolved against `project`.
  public func directory(in project: URL) -> URL { LaunchFiles.directory(cwd, in: project) }

  /// The task with its variables replaced by `values` and VS Code's own by what they stand for in `project`. An argument is quoted
  /// after its values are in, so the shell keeps it whole. Throws when a variable has no value.
  func filled(with values: [String: String], in project: URL) throws -> VSCodeTask {
    let missing = variables.filter { values[$0.key] == nil }
    guard missing.isEmpty else { throw ToolFailure("\(name) needs a value for \(missing.map(\.label).joined(separator: ", ")).") }

    let known = [
      "workspaceFolder": project.path, "workspaceFolderBasename": project.lastPathComponent, "cwd": project.path,
      "userHome": URL.homeDirectory.path, "pathSeparator": "/", "/": "/"
    ]
    let asked = values.filter { value in variables.contains { $0.key == value.key } }
    let fill = { (text: String) in
      text.replacing(/\$\{([^{}]+)\}/) { match in asked[String(match.1)] ?? known[String(match.1)] ?? String(match.0) }
    }

    return VSCodeTask(name: name, words: words.map(fill), isShell: isShell, cwd: cwd.map(fill), env: env?.mapValues(fill))
  }

  /// `filled`, with every password replaced by dots, for the log.
  func masked(with values: [String: String], in project: URL) throws -> VSCodeTask {
    let secrets = variables.filter { $0.kind == .password }.map { ($0.key, "••••") }
    return try filled(with: values.merging(secrets) { _, dots in dots }, in: project)
  }

  /// Finds `${input:id}` and `${name}`. A plain name is left to the shell when the shell, the environment, the task's `env` or the command itself sets it.
  fileprivate mutating func findVariables(inputs: [TasksFile.Input]) {
    let known: Set = ["workspaceFolder", "workspaceFolderBasename", "cwd", "userHome", "pathSeparator"]
    let shellOwn: Set = ["PWD", "OLDPWD", "RANDOM", "SECONDS", "LINENO", "UID", "EUID", "GID", "EGID", "PPID", "SHLVL", "IFS", "OPTARG", "OPTIND", "REPLY"]
    let inherited = ProcessInfo.processInfo.environment
    let line = words.joined(separator: " ")
    var seen: Set<String> = []

    func add(_ text: String, shellFills: Bool) {
      for match in text.matches(of: /\$\{(input:[^{}]+|[A-Za-z_][A-Za-z0-9_]*)\}/) {
        let key = String(match.1)

        if key.hasPrefix("input:") {
          guard seen.insert(key).inserted else { continue }

          let id = String(key.dropFirst("input:".count))
          variables.append(TaskVariable(key: key, input: inputs.first { $0.id == id }, id: id))
          continue
        }

        guard !known.contains(key), !shellOwn.contains(key), inherited[key] == nil, !shellFills || env?[key] == nil && !Self.assigns(key, in: line) else { continue }

        if seen.insert(key).inserted { variables.append(TaskVariable(key: key, label: key)) }
      }
    }

    for word in words { add(word, shellFills: true) }

    if let cwd { add(cwd, shellFills: false) }

    for (_, value) in (env ?? [:]).sorted(by: { $0.key < $1.key }) { add(value, shellFills: false) }
  }

  /// Whether a command line sets `name` itself: by `for`, `select`, `read`, `getopts`, `${name:=value}` or an assignment, also inside
  /// the script of a `bash -c`. `name=${name}` and `name=v${name}` only pass the value on.
  private static func assigns(_ name: String, in line: String) -> Bool {
    let loop = #"(for|select)\s+\#(name)\b"#
    let input = #"(read|getopts)\s([^;&|\n]*\s)?\#(name)\b"#
    let assignment = #"\#(name)\+?=(?![^\s;&|]*\$\{\#(name)\})"#
    let pattern = #"(^|[\s;&|({"'`])(\#(loop)|\#(input)|\#(assignment))|\$\{\#(name):?="#
    return line.range(of: pattern, options: .regularExpression) != nil
  }

  /// As VS Code passes a shell task's arguments: as they are, unless the shell would split or expand them.
  private static func shellQuoted(_ argument: String) -> String {
    guard argument.isEmpty || argument.hasPrefix("=") || argument.contains(/[^A-Za-z0-9_\-.\/=:@%+,]/) else { return argument }

    return "'" + argument.replacing("'", with: "'\\''") + "'"
  }
}

extension TaskVariable {
  /// An input without an entry in `inputs`, or of a type Theseus cannot run, asks for text.
  fileprivate init(key: String, input: TasksFile.Input?, id: String) {
    var kind = Kind.text

    if input?.type == "promptString", input?.password == true { kind = .password }

    if input?.type == "pickString", let options = input?.options, !options.isEmpty { kind = .choice(options) }

    self.init(key: key, label: input?.description ?? id, kind: kind, defaultValue: input?.default)
  }
}

extension LaunchFiles {
  /// Reads tasks.json's tasks that run a command, allowing JSON5 comments; throws when the file is missing or does not decode.
  public func tasks() throws -> [VSCodeTask] {
    let file: TasksFile

    do {
      let decoder = JSONDecoder()
      decoder.allowsJSON5 = true
      file = try decoder.decode(TasksFile.self, from: Data(contentsOf: tasksFile))
    } catch {
      throw ToolFailure("\(tasksFile.path) could not be read: \(error.localizedDescription)")
    }

    return (file.tasks ?? []).compactMap { entry in
      let options = entry.osx?.options ?? entry.options
      let command = entry.osx?.command ?? entry.command
      let args = (entry.osx?.args ?? entry.args ?? []).map(\.value)
      let isNpm = entry.type == "npm"
      let words = isNpm ? entry.script.map { ["npm", "run", $0] } : command.map { [$0] + args }

      guard let words, let name = entry.label ?? entry.script.map({ "npm: \($0)" }) else { return nil }

      var task = VSCodeTask(name: name, words: words, isShell: !isNpm && entry.type != "process", cwd: options?.cwd ?? entry.path, env: options?.env)
      task.findVariables(inputs: file.inputs ?? [])
      return task
    }
  }
}
