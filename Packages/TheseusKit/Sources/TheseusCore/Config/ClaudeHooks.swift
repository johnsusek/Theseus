import Foundation

extension ClaudeConfig {
  /// One handler under the `hooks` setting of a settings file: `{"<Event>": [{"matcher": "...", "hooks": [{"type": ..., ...}]}]}`.
  public struct Hook: Sendable, Equatable, Identifiable {
    /// The file, event and the handler's place in the event's list together.
    public var id: String { "\(file.path)#\(event)#\(group)#\(index)" }
    /// The event's name, such as `PreToolUse`.
    public let event: String
    /// Empty when the group has none, which matches every occurrence of the event.
    public let matcher: String
    /// command, http, mcp_tool, prompt or agent.
    public let type: String
    /// What the handler runs: a command and its arguments, an address, a server's tool or a prompt.
    public let command: String
    /// The scope of the settings file it is in.
    public let scope: Scope
    /// The project of a project or local settings file; nil otherwise.
    public let project: URL?
    /// The settings file it is in.
    public let file: URL
    /// The group's matcher with this one handler, as JSON with every header value hidden.
    public let definition: String
    /// The group's and the handler's place in the event's list, which tell apart handlers that read alike.
    let group: Int
    let index: Int
  }

  /// Every hook handler in `files`, by event name and then in the order each file lists them.
  public static func hooks(in files: [SettingsFile]) -> [Hook] {
    files.flatMap { file in
      let events = file.contents["hooks"] as? [String: Any] ?? [:]

      return events.keys.sorted().flatMap { event in
        (events[event] as? [[String: Any]] ?? []).enumerated().flatMap { group, entry in
          (entry["hooks"] as? [[String: Any]] ?? []).enumerated().map { index, handler in
            hook(handler, event: event, matcher: entry["matcher"] as? String ?? "", file: file, group: group, index: index)
          }
        }
      }
    }
  }

  private static func hook(_ handler: [String: Any], event: String, matcher: String, file: SettingsFile, group: Int, index: Int) -> Hook {
    var shown = handler
    shown["headers"] = (handler["headers"] as? [String: Any])?.mapValues { _ in hidden }

    let type = handler["type"] as? String ?? "command"
    let text = { (key: String) in handler[key] as? String ?? "" }
    let command = switch type {
    case "http": text("url")
    case "mcp_tool": [text("server"), text("tool")].filter { !$0.isEmpty }.joined(separator: "/")
    case "prompt", "agent": text("prompt")
    default: ([text("command")] + (handler["args"] as? [String] ?? [])).filter { !$0.isEmpty }.joined(separator: " ")
    }
    var definition: [String: Any] = ["hooks": [shown]]

    if !matcher.isEmpty { definition["matcher"] = matcher }

    return Hook(event: event, matcher: matcher, type: type, command: command, scope: file.scope, project: file.project, file: file.url, definition: prettyJSON(definition), group: group, index: index)
  }
}
