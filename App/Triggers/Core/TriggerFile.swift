import CryptoKit
import Foundation

/// A trigger file: Markdown whose frontmatter names the event and how the run goes, and whose body is the run's prompt.
struct TriggerFile: Equatable, Sendable {
  enum Event: Equatable, Sendable {
    case schedule(Schedule)
    /// Changes inside a file or folder.
    case file(URL)
    /// Only Run Now and Shortcuts start it.
    case manual
  }

  enum Problem: Error, Equatable, Sendable {
    case noFrontmatter
    case unreadable
    case missingKey(String)
    case badValue(key: String, value: String)
  }

  /// The file's absolute path, which identifies the trigger everywhere.
  var path: String
  var name: String
  var event: Event
  var model: String?
  var effort: String?
  var permissionMode: String
  var allow: [String]
  var gate: String?
  var notify: Bool
  var prompt: String
  /// The project the run works in, the folder holding `.claude/triggers`.
  var project: URL { URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

  static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  static func read(_ url: URL) throws -> (file: TriggerFile, hash: String) {
    let data = try Data(contentsOf: url)
    return (try parse(String(decoding: data, as: UTF8.self), path: url.path), hash(data))
  }

  /// A new trigger file's text: a daily schedule with every key filled in, and an empty prompt.
  static let template = """
    ---
    name: New trigger
    on: schedule
    every: day
    at: "09:00"
    model: opus
    effort: medium
    permission-mode: dontAsk
    allow:
    notify: false
    ---


    """

  /// The trigger folders of a project.
  static func folder(in project: URL) -> URL { project.appending(path: ".claude/triggers", directoryHint: .isDirectory) }

  static func files(in project: URL) -> [URL] {
    let urls = (try? FileManager.default.contentsOfDirectory(at: folder(in: project), includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  static func parse(_ text: String, path: String) throws -> TriggerFile {
    let lines = text.components(separatedBy: "\n")

    guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { throw Problem.noFrontmatter }

    var keys: [String: String] = [:]

    for line in lines[1..<end] {
      guard let colon = line.firstIndex(of: ":"), !line.hasPrefix("#") else { continue }

      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      keys[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    let project = URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let event: Event

    switch keys["on"] {
    case "schedule": event = .schedule(try Schedule(keys))
    case "file":
      guard let value = keys["path"], !value.isEmpty else { throw Problem.missingKey("path") }

      let expanded = (value as NSString).expandingTildeInPath
      event = .file(expanded.hasPrefix("/") ? URL(filePath: expanded) : project.appending(path: expanded))
    case "manual": event = .manual
    case nil: throw Problem.missingKey("on")
    case let other?: throw Problem.badValue(key: "on", value: other)
    }

    let modes = ["acceptEdits", "auto", "bypassPermissions", "manual", "dontAsk", "plan"]
    let mode = keys["permission-mode"] ?? "dontAsk"

    guard modes.contains(mode) else { throw Problem.badValue(key: "permission-mode", value: mode) }

    let notify = keys["notify"] ?? "false"

    guard ["true", "false"].contains(notify) else { throw Problem.badValue(key: "notify", value: notify) }

    let fallbackName = URL(filePath: path).deletingPathExtension().lastPathComponent
    let allow = (keys["allow"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

    return TriggerFile(path: path, name: keys["name"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName, event: event, model: keys["model"], effort: keys["effort"], permissionMode: mode, allow: allow, gate: keys["gate"], notify: notify == "true", prompt: body)
  }
}
