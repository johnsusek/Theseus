import Foundation

/// `/` commands completed in the prompt's first word, the only place the CLI runs one.
public enum SlashCompletion {
  public struct Row: Equatable, Sendable {
    /// The name, then the description, as the completion list shows it.
    public let label: String
    /// `/name ` as a pick inserts it.
    public let insertion: String
    /// The command's arguments, such as `[interval] [prompt]`; empty when it takes none.
    public let hint: String
  }

  private static let descriptionLength = 60

  /// From the slash to the caret, while the draft starts with a slash and the caret is still in that first word.
  public static func range(in text: String, caret: Int) -> NSRange? {
    let text = text as NSString
    guard text.hasPrefix("/"), caret >= 1, caret <= text.length else { return nil }

    let typed = NSRange(location: 0, length: caret)
    guard text.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: typed).location == NSNotFound else { return nil }

    return typed
  }

  /// Commands whose name or an alias starts with what follows the slash, by name. Names starting with `__` are the CLI's own plumbing.
  /// A name typed in full lists nothing, so Return sends it.
  public static func rows(for partial: String, in commands: [SkillSnapshot.Command]) -> [Row] {
    let typed = partial.drop { $0 == "/" }.lowercased()
    let listed = commands.filter { !$0.name.hasPrefix("__") }

    if !typed.isEmpty, listed.contains(where: { ([$0.name] + $0.aliases).contains { $0.lowercased() == typed } }) { return [] }

    let matches = listed.filter { command in ([command.name] + command.aliases).contains { $0.lowercased().hasPrefix(typed) } }

    return matches.sorted { $0.name.lowercased() < $1.name.lowercased() }.map { command in
      let line = command.description.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
      let description = line.count > descriptionLength ? line.prefix(descriptionLength - 1).trimmingCharacters(in: .whitespaces) + "…" : line
      let label = description.isEmpty ? command.name : "\(command.name)  \(description)"
      return Row(label: label, insertion: "/\(command.name) ", hint: command.argumentHint)
    }
  }
}
