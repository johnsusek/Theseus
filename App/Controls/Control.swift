import AppKit
import CryptoKit

/// A repeatable project task the agent registers and the user runs from Theseus: a button for a task that finishes, a toggle for one that runs until stopped.
/// Controls live in the project's `.claude/theseus-controls.json`.
struct Control: Decodable, Equatable, Identifiable {
  enum Kind: String, Decodable { case button, toggle }

  struct Param: Decodable, Equatable {
    enum Kind: String, Decodable { case `enum`, bool, string, path }

    var name: String
    /// The label shown beside its field; the name stands in when absent.
    var title: String?
    var type: Kind
    /// For an enum: the values to pick from.
    var options: [String]?
    /// For a bool: "true" or "false", off when absent.
    var `default`: String?
    /// For a bool: the command text inserted while it is on.
    var text: String?

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable { case name, title, type, options, `default`, text }
  }

  var id: String
  var title: String
  var kind: Kind
  /// Run with zsh. `{name}` inserts a param's value, shell-quoted.
  var command: String
  /// Where the command runs, relative to the project. The project itself when nil.
  var directory: String?
  /// An SF Symbol name.
  var symbol: String?
  /// The title of the section the control is listed under.
  var group: String?
  /// One sentence on what the control does.
  var help: String?
  /// For a toggle: the page a running server serves.
  var url: String?
  var params: [Param] = []

  fileprivate enum CodingKeys: String, CodingKey, CaseIterable { case id, title, kind, command, directory, symbol, group, help, url, params }
}

// Decoding lives in extensions so the memberwise initializers stay.
extension Control {
  init(from decoder: Decoder) throws {
    try rejectUnknownKeys(decoder, CodingKeys.self)
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    title = try container.decode(String.self, forKey: .title)
    kind = try container.decode(Kind.self, forKey: .kind)
    command = try container.decode(String.self, forKey: .command)
    directory = try container.decodeIfPresent(String.self, forKey: .directory)
    symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
    group = try container.decodeIfPresent(String.self, forKey: .group)
    help = try container.decodeIfPresent(String.self, forKey: .help)
    url = try container.decodeIfPresent(String.self, forKey: .url)
    params = try container.decodeIfPresent([Param].self, forKey: .params) ?? []
  }
}

extension Control.Param {
  init(from decoder: Decoder) throws {
    try rejectUnknownKeys(decoder, CodingKeys.self)
    let container = try decoder.container(keyedBy: CodingKeys.self)
    name = try container.decode(String.self, forKey: .name)
    title = try container.decodeIfPresent(String.self, forKey: .title)
    type = try container.decode(Kind.self, forKey: .type)
    options = try container.decodeIfPresent([String].self, forKey: .options)
    `default` = try container.decodeIfPresent(String.self, forKey: .default)
    text = try container.decodeIfPresent(String.self, forKey: .text)
  }
}

struct ControlError: LocalizedError {
  let errorDescription: String?

  init(_ message: String) { errorDescription = message }
}

// MARK: Validation

extension Control {
  /// What is wrong with this control, worded for the agent that wrote it. Empty when it is valid.
  var problems: [String] {
    var problems: [String] = []
    let placeholders = Self.placeholders(in: command)
    let names = Set(params.map(\.name))

    if id.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) == nil { problems.append("id \"\(id)\" must be a lowercase slug, such as build or dev-server.") }
    if title.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("title is empty.") }
    if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("command is empty.") }
    if let directory, directory.hasPrefix("/") || directory.split(separator: "/").contains("..") { problems.append("directory \"\(directory)\" must be relative to the project and inside it.") }
    if let symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil { problems.append("symbol \"\(symbol)\" is not an SF Symbol name.") }

    if let url {
      if kind != .toggle { problems.append("url is only for toggles.") }
      if URL(string: url)?.scheme == nil { problems.append("url \"\(url)\" is not a full URL, such as http://localhost:5173.") }
    }

    for placeholder in placeholders where !names.contains(placeholder.name) { problems.append("command uses {\(placeholder.name)}, but no param has that name.") }
    for placeholder in placeholders where placeholder.isQuoted { problems.append("{\(placeholder.name)} is inside quotes; write it bare, since Theseus quotes the value itself.") }

    for (index, param) in params.enumerated() {
      let label = "param \(param.name)"

      if param.name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) == nil { problems.append("param name \"\(param.name)\" must be letters, digits and underscores.") }
      if params[..<index].contains(where: { $0.name == param.name }) { problems.append("two params are named \(param.name).") }
      if let title = param.title, title.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(label) has an empty title; leave title out to show the name.") }
      if !placeholders.contains(where: { $0.name == param.name }) { problems.append("\(label) has no {\(param.name)} in the command.") }
      if param.type != .enum, param.options != nil { problems.append("\(label) has options, which only an enum takes.") }
      if param.type != .bool, param.text != nil { problems.append("\(label) has text, which only a bool takes.") }

      switch param.type {
      case .enum:
        guard let options = param.options, !options.isEmpty else {
          problems.append("\(label) is an enum without options.")
          continue
        }

        if let value = param.default, !options.contains(value) { problems.append("\(label) defaults to \"\(value)\", which is not one of its options.") }
      case .bool:
        if param.text?.isEmpty ?? true { problems.append("\(label) is a bool without text, the command text inserted while it is on.") }
        if let value = param.default, value != "true", value != "false" { problems.append("\(label) defaults to \"\(value)\", but a bool's default is true or false.") }
      case .string, .path:
        break
      }
    }

    return problems
  }

  /// Throws every problem of every control at once, and ids used twice.
  static func validate(_ controls: [Control]) throws {
    var problems: [String] = []

    for (index, control) in controls.enumerated() {
      problems += control.problems.map { "\(control.id): \($0)" }

      if controls[..<index].contains(where: { $0.id == control.id }) { problems.append("two controls have id \(control.id).") }
    }

    guard problems.isEmpty else { throw ControlError(problems.joined(separator: "\n")) }
  }
}

// MARK: Commands

extension Control {
  /// A `{name}` in the command, outside a `${...}` shell expansion. `isQuoted` when it sits inside quotes, where a quoted value would keep its quote marks.
  struct Placeholder: Equatable {
    var name: String
    var range: Range<String.Index>
    var isQuoted: Bool
  }

  static func placeholders(in command: String) -> [Placeholder] {
    var found: [Placeholder] = []
    var quote: Character?
    var index = command.startIndex

    while index < command.endIndex {
      let character = command[index]
      let next = command.index(after: index)

      if character == "\\", quote != "'" {
        index = next < command.endIndex ? command.index(after: next) : next
        continue
      }

      if character == "'" || character == "\"" {
        if quote == nil { quote = character } else if quote == character { quote = nil }
      } else if character == "{", index == command.startIndex || command[command.index(before: index)] != "$", let match = command[index...].prefixMatch(of: /\{([A-Za-z_][A-Za-z0-9_]*)\}/) {
        found.append(Placeholder(name: String(match.output.1), range: match.range, isQuoted: quote != nil))
        index = match.range.upperBound
        continue
      }

      index = next
    }

    return found
  }

  /// The command with each placeholder replaced by its param's value, or its default. A bool takes "true" or "false".
  func rendered(_ values: [String: String]) throws -> String {
    for name in values.keys where !params.contains(where: { $0.name == name }) {
      throw ControlError("\(id) has no param \(name). Its params are: \(params.isEmpty ? "none" : params.map(\.name).joined(separator: ", ")).")
    }

    var text = command

    for placeholder in Self.placeholders(in: command).reversed() {
      guard let param = params.first(where: { $0.name == placeholder.name }) else { throw ControlError("\(id) uses {\(placeholder.name)}, but no param has that name.") }

      text.replaceSubrange(placeholder.range, with: try param.inserted(values[param.name]))
    }

    return text
  }

  /// A digest of everything that decides what runs, so an approval stops counting once any of it changes.
  var approvalHash: String {
    let unlabeled = params.map { param in
      var copy = param
      copy.title = nil
      return copy.json
    }
    let text = OrderedJSON.fields([("command", .string(command)), ("directory", directory.map(OrderedJSON.string) ?? .null), ("params", .list(unlabeled))]).text()
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  func approvalHash(command: String, directory: URL) -> String {
    let text = OrderedJSON.list([.string(approvalHash), .string(command), .string(directory.path)]).text()
    return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

extension Control.Param {
  /// The text that replaces this param's placeholder.
  func inserted(_ value: String?) throws -> String {
    let value = value ?? `default`

    switch type {
    case .bool:
      guard let value, value != "false" else { return "" }
      guard value == "true" else { throw ControlError("\(name) is a bool, so its value is true or false, not \"\(value)\".") }

      return text ?? ""
    case .enum:
      let options = options ?? []
      let picked = value ?? options.first ?? ""
      guard options.contains(picked) else { throw ControlError("\(name) is one of \(options.joined(separator: ", ")), not \"\(picked)\".") }

      return shellQuoted(picked)
    case .string:
      return shellQuoted(value ?? "")
    case .path:
      guard let value, !value.isEmpty else { throw ControlError("\(name) needs a path.") }

      return shellQuoted(value)
    }
  }
}

/// `value` as one shell word that expands to nothing else: bare when it holds only safe characters, single-quoted otherwise.
func shellQuoted(_ value: String) -> String {
  if !value.isEmpty, value.wholeMatch(of: /[A-Za-z0-9_\-.,\/:=@%+]+/) != nil { return value }

  return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// MARK: File

/// The project's `.claude/theseus-controls.json`: `{"controls": [...]}`, written with two-space indent and its keys in a fixed order.
enum ControlFile {
  static let path = ".claude/theseus-controls.json"

  private struct Contents: Decodable {
    var controls: [Control]
  }

  /// Decodes and validates the file, with errors that name where the problem is.
  static func controls(from data: Data) throws -> [Control] {
    let controls = try decoded(Contents.self, from: data).controls
    try Control.validate(controls)
    return controls
  }

  /// One control, as a tool call's input gives it, decoded and validated on its own; `Control.validate` checks it against the others.
  static func control(from data: Data) throws -> Control {
    let control = try decoded(Control.self, from: data)
    try Control.validate([control])
    return control
  }

  private static func decoded<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch let error as DecodingError {
      throw ControlError(describe(error))
    }
  }

  static func text(_ controls: [Control]) -> String {
    OrderedJSON.fields([("controls", .list(controls.map(\.json)))]).text() + "\n"
  }

  private static func describe(_ error: DecodingError) -> String {
    func place(_ path: [CodingKey]) -> String {
      let text = path.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
      return text.isEmpty ? "" : "at \(text.drop { $0 == "." }): "
    }

    switch error {
    case .keyNotFound(let key, let context): return place(context.codingPath) + "missing \(key.stringValue)."
    case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): return place(context.codingPath) + context.debugDescription
    @unknown default: return error.localizedDescription
    }
  }
}

/// Throws when the object being decoded has keys the type does not know, such as a misspelled "comand".
private func rejectUnknownKeys<Keys: CodingKey & CaseIterable>(_ decoder: Decoder, _ keys: Keys.Type) throws {
  let known = Set(Keys.allCases.map(\.stringValue))
  let found = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
  guard let unknown = found.first(where: { !known.contains($0) }) else { return }

  throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "unknown key \(unknown); the keys are \(Keys.allCases.map(\.stringValue).joined(separator: ", "))."))
}

private struct AnyKey: CodingKey {
  var stringValue: String
  var intValue: Int?

  init(stringValue: String) { self.stringValue = stringValue }

  init?(intValue: Int) { return nil }
}

/// JSON whose object keys keep their order, which `JSONEncoder` does not promise.
private indirect enum OrderedJSON {
  case string(String)
  case list([OrderedJSON])
  case fields([(String, OrderedJSON)])
  case null

  /// Lists of strings stay on one line; null fields are left out.
  func text(indent: String = "") -> String {
    let inner = indent + "  "

    switch self {
    case .string(let value):
      return jsonString(value)
    case .null:
      return "null"
    case .list(let items):
      if items.allSatisfy({ if case .string = $0 { true } else { false } }) { return "[" + items.map { $0.text() }.joined(separator: ", ") + "]" }

      return "[\n" + items.map { inner + $0.text(indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
    case .fields(let fields):
      let shown = fields.filter { if case .null = $0.1 { false } else { true } }
      guard !shown.isEmpty else { return "{}" }

      return "{\n" + shown.map { inner + jsonString($0.0) + ": " + $0.1.text(indent: inner) }.joined(separator: ",\n") + "\n\(indent)}"
    }
  }

  private func jsonString(_ value: String) -> String {
    var result = "\""

    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": result += "\\\""
      case "\\": result += "\\\\"
      case "\n": result += "\\n"
      case "\r": result += "\\r"
      case "\t": result += "\\t"
      default: result += scalar.value < 0x20 ? String(format: "\\u%04x", scalar.value) : String(scalar)
      }
    }

    return result + "\""
  }
}

private extension Control {
  var json: OrderedJSON {
    let optional = { (value: String?) in value.map(OrderedJSON.string) ?? .null }
    return .fields([("id", .string(id)), ("title", .string(title)), ("kind", .string(kind.rawValue)), ("group", optional(group)), ("symbol", optional(symbol)), ("help", optional(help)), ("command", .string(command)), ("directory", optional(directory)), ("url", optional(url)), ("params", params.isEmpty ? .null : .list(params.map(\.json)))])
  }
}

private extension Control.Param {
  var json: OrderedJSON {
    .fields([("name", .string(name)), ("title", title.map(OrderedJSON.string) ?? .null), ("type", .string(type.rawValue)), ("options", options.map { .list($0.map(OrderedJSON.string)) } ?? .null), ("default", `default`.map(OrderedJSON.string) ?? .null), ("text", text.map(OrderedJSON.string) ?? .null)])
  }
}
