import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension InitializeInfo.Model {
  /// The name without its version: "Opus" for "Opus 5.5". A current model goes by it where it stands for its family.
  public var familyName: String {
    let words = displayName.split(separator: " ")
    guard words.count > 1, words.last?.first?.isNumber == true else { return displayName }

    return words.dropLast().joined(separator: " ")
  }
}

/// A code typed before a colon at the start of a draft, which picks a model for that send, and an effort unless it is the model's
/// letter alone: `o`, `oh`, `omax`.
public struct Shortcode: Hashable {
  public var code: String
  /// A `value` from the current models.
  public var model: String
  /// Nil for the model's letter alone, which keeps the session's effort.
  public var effort: String?

  public var favorite: Favorite { Favorite(model: model, effort: effort) }

  /// Every current model's codes: its name's first letter, then that letter with each effort level's. A level whose letter an
  /// earlier level took is spelled out, so Max after Medium is `max`. A model whose letter an earlier model took gets none.
  public static func all(for models: [InitializeInfo.Model]) -> [Shortcode] {
    var letters: Set<String> = []
    var codes: [Shortcode] = []

    for model in models.current {
      guard let letter = model.displayName.first?.lowercased(), letters.insert(letter).inserted else { continue }

      var taken: Set<String> = []
      codes.append(Shortcode(code: letter, model: model.value))

      for level in model.supportedEffortLevels ?? [] {
        let initial = effortName(level).prefix(1).lowercased()
        let suffix = taken.insert(initial).inserted ? initial : level
        codes.append(Shortcode(code: letter + suffix, model: model.value, effort: level))
      }
    }

    return codes
  }

  /// A known `code: ` and its prefix length. A model-only code keeps the session's effort if the model supports it.
  public static func prefix(of draft: String, among models: [InitializeInfo.Model], keeping effort: String?) -> (shortcode: Shortcode, length: Int)? {
    guard let colon = draft.firstIndex(of: ":") else { return nil }

    let code = draft[..<colon].lowercased()
    let rest = draft[draft.index(after: colon)...]
    guard rest.first?.isWhitespace == true, var shortcode = all(for: models).first(where: { $0.code == code }) else { return nil }

    if shortcode.effort == nil, let effort, models.model(value: shortcode.model)?.supportedEffortLevels?.contains(effort) == true {
      shortcode.effort = effort
    }

    let spaces = rest.prefix { $0.isWhitespace && !$0.isNewline }
    return (shortcode, draft.distance(from: draft.startIndex, to: spaces.endIndex))
  }
}
