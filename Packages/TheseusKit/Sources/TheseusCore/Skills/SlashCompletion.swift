import Foundation

/// `/` commands completed in the prompt's first word, the only place the CLI runs one.
public enum SlashCompletion {
  /// One command the `/` menu lists.
  public struct Row: Equatable, Sendable {
    /// The command's name, without the slash.
    public let name: String
    /// The description's first line; empty when the command has none.
    public let description: String
    /// `/name ` as a pick inserts it.
    public let insertion: String
    /// The command's arguments, such as `[interval] [prompt]`; empty when it takes none.
    public let hint: String
  }

  /// What the prompt's `/` menu lists as the draft and its caret change.
  public struct Menu: Equatable, Sendable {
    /// The rows listed; none while the menu is closed.
    public private(set) var rows: [Row] = []
    /// Esc closed the menu, which stays closed until the caret leaves the first word.
    private var isDismissed = false

    public init() {}

    /// Lists the matches for the first word up to the caret. Only typing opens the menu; a caret move filters or closes an open one.
    public mutating func update(text: String, selection: NSRange, typed: Bool, commands: () -> SkillSnapshot) {
      guard selection.length == 0, let range = SlashCompletion.range(in: text, caret: selection.location) else {
        rows = []
        isDismissed = false
        return
      }

      guard !isDismissed, typed || !rows.isEmpty else { return }

      rows = SlashCompletion.rows(for: (text as NSString).substring(with: range), in: commands())
    }

    /// Closes the menu until the next typing in the first word.
    public mutating func close() { rows = [] }

    /// Closes the menu for as long as the caret stays in the first word.
    public mutating func dismiss() {
      rows = []
      isDismissed = true
    }
  }

  /// From the slash to the caret, while the draft starts with a slash and the caret is still in that first word.
  public static func range(in text: String, caret: Int) -> NSRange? {
    let text = text as NSString
    guard text.hasPrefix("/"), caret >= 1, caret <= text.length else { return nil }

    let typed = NSRange(location: 0, length: caret)
    guard text.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: typed).location == NSNotFound else { return nil }

    return typed
  }

  /// Built-in commands that are retired, act only on the CLI's terminal view, run only in server-launched sessions, work through
  /// claude.ai or cloud sessions, that Theseus does itself (New Conversation, Compact, the context and usage gauges, the model,
  /// effort and fast controls, Rename, and the Projects window's MCP Servers and Doctor), or that John chose not to list.
  static let hidden: Set<String> = [
    "agents", "extra-usage", "color", "focus", "heapdump", "workflow-launch-exec",
    "ultrareview", "send-to-project", "design", "slides", "whiteboard", "design-sync", "design-consent", "design-revoke",
    "clear", "compact", "context", "usage", "usage-credits", "model", "effort", "fast", "rename", "mcp", "doctor",
    "recap", "config", "auto-mode-setup", "run-skill-generator", "list-agents", "import", "debug", "team-onboarding"
  ]

  /// The CLI's own commands whose name or an alias starts with what follows the slash, by name, those matched by name ahead of those
  /// matched by an alias. Skills are left out, counted as the Skills list counts them: ones Claude can load, and ones the CLI didn't
  /// build in. Names starting with `__` are the CLI's own plumbing. A name typed in full lists nothing, so Return sends it.
  public static func rows(for partial: String, in snapshot: SkillSnapshot) -> [Row] {
    let typed = partial.drop { $0 == "/" }.lowercased()
    let listed = listed(in: snapshot)

    if !typed.isEmpty, listed.contains(where: { ([$0.name] + $0.aliases).contains { $0.lowercased() == typed } }) { return [] }

    let matches = listed.filter { command in ([command.name] + command.aliases).contains { $0.lowercased().hasPrefix(typed) } }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    let named = matches.filter { $0.name.lowercased().hasPrefix(typed) }
    let aliased = matches.filter { !$0.name.lowercased().hasPrefix(typed) }

    return (named + aliased).map { command in
      let description = command.description.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
      return Row(name: command.name, description: description, insertion: "/\(command.name) ", hint: command.argumentHint)
    }
  }

  /// The CLI's own commands the menu can list: built in, not a skill, not plumbing and not hidden.
  public static func listed(in snapshot: SkillSnapshot) -> [SkillSnapshot.Command] {
    let skills = Set(snapshot.loadable.map(\.name))
    return snapshot.commands.filter { $0.builtin && !skills.contains($0.name) && !$0.name.hasPrefix("__") && !hidden.contains($0.name) }
  }
}
