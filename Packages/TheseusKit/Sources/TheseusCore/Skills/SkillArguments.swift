import Foundation

public extension Skill {
  /// The names in a frontmatter `arguments` field, which `frontmatter(of:)` reads as `a, b` from a list, as `a b` from a string and as
  /// `[a b]` from a bracketed list without commas.
  static func argumentNames(declared: String) -> [String] { declared.split { $0 == "," || $0 == "[" || $0 == "]" || $0.isWhitespace }.map(String.init) }

  /// One name per `[...]` or `<...>` group, named by its text, and one per word outside a group. A trailing `...` is dropped from a name.
  static func argumentNames(hint: String) -> [String] {
    var names: [String] = []
    var word = ""
    var closer: Character?

    func finish() {
      var name = word.trimmingCharacters(in: .whitespaces)

      while name.hasSuffix("...") { name = String(name.dropLast(3)).trimmingCharacters(in: .whitespaces) }

      if !name.isEmpty { names.append(name) }

      word = ""
    }

    for character in hint {
      if let open = closer {
        if character == open {
          finish()
          closer = nil
        } else {
          word.append(character)
        }
      } else if character == "[" || character == "<" {
        finish()
        closer = character == "[" ? "]" : ">"
      } else if character.isWhitespace {
        finish()
      } else {
        word.append(character)
      }
    }

    finish()
    return names
  }

  /// What a start screen row sends: `/name`, then each trimmed value after a space, in field order. Empty values at the end are left off,
  /// and one before a filled value goes as `""`. The CLI splits named arguments as a shell does, so such a value with whitespace, a quote
  /// or a backslash goes in double quotes, with its `"` and `\` escaped; a hint's values go as typed, since such a command usually reads
  /// them all through `$ARGUMENTS`.
  func message(_ values: [String]) -> String {
    var kept = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

    while kept.last?.isEmpty == true { kept.removeLast() }

    let sent = kept.map { value in
      if value.isEmpty { return "\"\"" }

      guard namesArguments, value.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\" }) else { return value }

      return "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    return (["/\(name)"] + sent).joined(separator: " ")
  }
}

/// A command bookmark with the skill it names, a row on the start screen's Commands panel.
public struct BookmarkedCommand: Equatable, Sendable {
  public let link: ItemLink
  public let skill: Skill

  /// The command bookmarks of `project`, in bookmark order, that name a skill in `skills` the user can run.
  public static func rows(_ bookmarks: [ItemLink], skills: [Skill], project: URL) -> [BookmarkedCommand] {
    let path = project.standardizedFileURL.path
    let runnable = Dictionary(skills.filter(\.userInvocable).map { ($0.name, $0) }) { first, _ in first }

    return bookmarks.compactMap { link in
      guard link.kind == .command, link.project == path, let skill = runnable[link.key] else { return nil }

      return BookmarkedCommand(link: link, skill: skill)
    }
  }
}
