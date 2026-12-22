import CryptoKit
import Foundation
import TheseusStorage

/// A trigger file: Markdown whose frontmatter names the event and how the run goes, and whose body is the run's prompt.
public struct TriggerFile: Equatable, Sendable {
  public enum Event: Equatable, Sendable {
    case schedule(Schedule)
    /// Changes inside a file or folder.
    case file(URL)
    /// Only Run Now and Shortcuts start it.
    case manual
    /// Files the person dropped into an applet. Only an applet's triggers take it.
    case attachments
  }

  public enum Problem: Error, Equatable, Sendable {
    case noFrontmatter
    case unreadable
    case missingKey(String)
    case badValue(key: String, value: String)
    /// A key an applet trigger may not carry, since Theseus runs it confined like any applet session.
    case appletKey(String)
    case attachmentsOutsideApplet
  }

  /// The folder of the applets' library, which Theseus's `LocalArtifacts.library` names too.
  public static let library = AppPaths.support.appending(path: "Applets", directoryHint: .isDirectory)
  /// The keys an applet trigger may not carry, since each widens what a run may do.
  static let appletForbiddenKeys = ["gate", "allow", "permission-mode", "path"]

  /// Whether the file at `path` is inside the library, so it is an applet's trigger.
  public static func isAppletTrigger(_ path: String, library: URL = TriggerFile.library) -> Bool {
    URL(filePath: path).standardizedFileURL.path.hasPrefix(library.standardizedFileURL.path + "/")
  }

  /// The file's absolute path, which identifies the trigger everywhere.
  public var path: String
  public var name: String
  public var event: Event
  public var model: String?
  public var effort: String?
  public var permissionMode: String
  public var allow: [String]
  public var gate: String?
  public var notify: Bool
  /// Lists each run's session among the project's conversations instead of only under the trigger.
  public var listRuns: Bool
  public var prompt: String
  /// The project the run works in, the folder holding `.claude/triggers`.
  public var project: URL { URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

  public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  /// The hash covers the project files the gate names too, so a pulled commit that rewrites a gate script needs a new approval.
  public static func read(_ url: URL) throws -> (file: TriggerFile, hash: String) {
    let data = try Data(contentsOf: url)
    let file = try parse(String(decoding: data, as: UTF8.self), path: url.path)
    return (file, hash(data + (try gateFiles(file))))
  }

  /// The path and bytes of each file inside the project that a word of the gate names, such as `scripts/has-news.sh`.
  static func gateFiles(_ file: TriggerFile) throws -> Data {
    guard let gate = file.gate else { return Data() }

    let project = file.project.standardizedFileURL.path + "/"
    var data = Data()

    for word in gate.split(whereSeparator: { $0.isWhitespace || ";|&()<>`".contains($0) }) {
      let expanded = (unquoted(String(word)) as NSString).expandingTildeInPath
      let url = (expanded.hasPrefix("/") ? URL(filePath: expanded) : file.project.appending(path: expanded)).standardizedFileURL
      var isFolder: ObjCBool = false

      guard url.path.hasPrefix(project), FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }

      data += Data(url.path.utf8) + (try Data(contentsOf: url))
    }

    return data
  }

  /// A new trigger file's text: a daily schedule with every key filled in, and an empty prompt.
  public static let template = """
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
    list-runs: false
    ---


    """

  /// The trigger folders of a project.
  public static func folder(in project: URL) -> URL { project.appending(path: ".claude/triggers", directoryHint: .isDirectory) }

  public static func files(in project: URL) -> [URL] {
    let folder = folder(in: project)
    let urls: [URL]

    do {
      urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Triggers \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      return []
    }

    return urls.filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The value inside one pair of matching quotes around all of it, or the value as written. `"a" "b"` stays whole, since its first
  /// quote closes before the end.
  static func unquoted(_ value: String) -> String {
    guard value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote else { return value }

    let inner = value.dropFirst().dropLast()
    return inner.contains(quote) ? value : String(inner)
  }

  public static func parse(_ text: String, path: String, library: URL = TriggerFile.library) throws -> TriggerFile {
    let lines = text.components(separatedBy: "\n")

    guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { throw Problem.noFrontmatter }

    var keys: [String: String] = [:]

    for line in lines[1..<end] {
      guard let colon = line.firstIndex(of: ":"), !line.hasPrefix("#") else { continue }

      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      keys[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = unquoted(value)
    }

    let project = URL(filePath: path).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let inApplet = isAppletTrigger(path, library: library)
    let event: Event

    if inApplet, let key = appletForbiddenKeys.first(where: { !(keys[$0] ?? "").isEmpty }) { throw Problem.appletKey(key) }

    switch keys["on"] {
    case "attachments":
      guard inApplet else { throw Problem.attachmentsOutsideApplet }

      event = .attachments
    case "schedule": event = .schedule(try Schedule(keys))
    case "file":
      guard let value = keys["path"], !value.isEmpty else { throw Problem.missingKey("path") }

      let expanded = (value as NSString).expandingTildeInPath
      event = .file(expanded.hasPrefix("/") ? URL(filePath: expanded) : project.appending(path: expanded))
    case "manual": event = .manual
    case nil: throw Problem.missingKey("on")
    case let other?: throw Problem.badValue(key: "on", value: other)
    }

    let modes = ["acceptEdits", "auto", "manual", "dontAsk", "plan"]
    let mode = keys["permission-mode"] ?? "dontAsk"

    guard modes.contains(mode) else { throw Problem.badValue(key: "permission-mode", value: mode) }

    func flag(_ key: String) throws -> Bool {
      let value = keys[key] ?? "false"

      guard ["true", "false"].contains(value) else { throw Problem.badValue(key: key, value: value) }

      return value == "true"
    }

    let fallbackName = URL(filePath: path).deletingPathExtension().lastPathComponent
    let allow = (keys["allow"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

    return TriggerFile(path: path, name: keys["name"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName, event: event, model: keys["model"], effort: keys["effort"], permissionMode: mode, allow: allow, gate: keys["gate"], notify: try flag("notify"), listRuns: try flag("list-runs"), prompt: body)
  }
}

extension TriggerFile.Problem: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .noFrontmatter: String(localized: .triggerProblemNoFrontmatter)
    case .unreadable: String(localized: .triggerProblemUnreadable)
    case .missingKey(let key): String(localized: .triggerProblemMissingKey(key: key))
    case .badValue(let key, let value): String(localized: .triggerProblemBadValue(key: key, value: value))
    case .appletKey(let key): String(localized: .triggerProblemAppletKey(key: key))
    case .attachmentsOutsideApplet: String(localized: .triggerProblemAttachmentsOutsideApplet)
    }
  }
}
