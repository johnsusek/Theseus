import Foundation

extension UserScope {
  /// `{"<name>": {type, command, args, env} or {type, url, headers}}`. A server with no `type` runs a command.
  static func servers(in json: [String: Any], source: Source, definedIn: URL) -> [Server] {
    json.compactMap { name, value in
      guard let entry = value as? [String: Any] else { return nil }

      let kind: Server.Kind = switch entry["type"] as? String {
      case "http": .http
      case "sse": .sse
      default: .stdio
      }
      let keys = { (key: String) in ((entry[key] as? [String: Any])?.keys).map { $0.sorted() } ?? [] }

      return Server(name: name, source: source, kind: kind, command: entry["command"] as? String ?? "", arguments: entry["args"] as? [String] ?? [], address: entry["url"] as? String ?? "", environmentKeys: keys("env"), headerKeys: keys("headers"), definedIn: definedIn)
    }
  }

  /// `{"<Event>": [{matcher, hooks: [{type, command}]}]}`, one row per hook, in the file's order within each event.
  static func hooks(in json: [String: Any], source: Source, file: URL) -> [Hook] {
    json.keys.sorted().flatMap { event in
      (json[event] as? [[String: Any]] ?? []).enumerated().flatMap { group, entry in
        (entry["hooks"] as? [[String: Any]] ?? []).enumerated().map { index, hook in
          Hook(id: "\(file.path)#\(event)/\(group)/\(index)", event: event, matcher: entry["matcher"] as? String ?? "", command: hook["command"] as? String ?? hook["prompt"] as? String ?? "", source: source, file: file)
        }
      }
    }
  }

  /// `{allow: [], ask: [], deny: [], additionalDirectories: []}`.
  static func permissions(in json: [String: Any], source: Source, file: URL) -> [Permission] {
    let lists: [(String, Permission.Behavior)] = [("allow", .allow), ("ask", .ask), ("deny", .deny), ("additionalDirectories", .directory)]

    return lists.flatMap { key, behavior in
      (json[key] as? [String] ?? []).map { Permission(rule: $0, behavior: behavior, source: source, file: file) }
    }
  }
}
