import ClaudeEngine
import ClaudeWorkspace

/// A code typed before a colon at the start of a draft, which picks a model for that send, and an effort unless it is the model's
/// letter alone: `o`, `oh`, `omax`. A custom model has its letter alone: `q` for `qwen3-coder`.
public struct Shortcode: Hashable {
  /// What is typed before the colon, such as `oh`.
  public var code: String
  /// A `value` from the current models, or a custom model's id.
  public var model: String
  /// Nil for the model's letter alone, which keeps the session's effort.
  public var effort: String?
  /// The custom model the code picks; nil for a Claude model.
  public var customModel: CustomModelRef?

  /// Every current model's codes: its name's first letter, then that letter with each effort level's. A level whose letter an
  /// earlier level took is spelled out, so Max after Medium is `max`. Then each custom model's letter, from its id after any
  /// publisher (`qwen/qwen3` is `q`). A model whose letter an earlier model took gets none.
  public static func all(for models: [InitializeInfo.Model], custom: [CustomModelRef] = []) -> [Shortcode] {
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

    for ref in custom {
      let name = ref.modelId.split(separator: "/").last ?? ""
      guard let letter = name.first?.lowercased(), letters.insert(letter).inserted else { continue }

      codes.append(Shortcode(code: letter, model: ref.modelId, customModel: ref))
    }

    return codes
  }

  /// The known `code: ` that opens `draft` and its prefix length, which counts the spaces after the colon; nil when the draft opens
  /// with no known code.
  public static func prefix(of draft: String, among models: [InitializeInfo.Model], custom: [CustomModelRef] = []) -> (shortcode: Shortcode, length: Int)? {
    guard let colon = draft.firstIndex(of: ":") else { return nil }

    let code = draft[..<colon].lowercased()
    let rest = draft[draft.index(after: colon)...]
    guard rest.first?.isWhitespace == true, let shortcode = all(for: models, custom: custom).first(where: { $0.code == code }) else { return nil }

    let spaces = rest.prefix { $0.isWhitespace && !$0.isNewline }
    return (shortcode, draft.distance(from: draft.startIndex, to: spaces.endIndex))
  }

  /// A model-only code keeps the session's `effort` if the model supports it.
  public func keeping(_ effort: String?, among models: [InitializeInfo.Model]) -> Shortcode {
    guard self.effort == nil, let effort, models.model(value: model)?.supportedEffortLevels?.contains(effort) == true else { return self }

    var kept = self
    kept.effort = effort
    return kept
  }
}
