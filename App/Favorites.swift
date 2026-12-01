import ClaudeEngine
import Foundation
import Observation

/// A model and effort picked from a menu, with a Command-digit shortcut, or by a prefix code at the start of a message, such as `fe: `.
struct Favorite: Codable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`, so it follows that model's latest version.
  var model: String
  /// Nil for a model without effort levels.
  var effort: String?
  /// Lowercase letters typed before a colon. Empty until set when the default was taken.
  var code: String

  enum Problem: Equatable {
    case missingModel, missingEffort
  }

  func title(among models: [InitializeInfo.Model]) -> String {
    let name = models.first { $0.value == model }?.displayName ?? model
    guard let effort else { return name }

    return name + " " + effortName(effort)
  }

  /// Whether a session running the resolved `model` id at `effort` already runs this favorite.
  func isApplied(model id: String?, effort level: String?, among models: [InitializeInfo.Model]) -> Bool {
    guard let info = models.first(where: { $0.value == model }) else { return false }

    return (info.resolvedModel ?? info.value) == id && effort == level
  }

  /// Why the session cannot apply this favorite, or nil when it can.
  func problem(among models: [InitializeInfo.Model]) -> Problem? {
    guard let info = models.first(where: { $0.value == model }) else { return .missingModel }
    guard let effort else { return nil }

    return info.supportedEffortLevels?.contains(effort) == true ? nil : .missingEffort
  }

  /// The model's first letter and the effort's: `fe` for Fable Extra High.
  static func defaultCode(model: InitializeInfo.Model, effort: String?) -> String {
    let letters = [model.displayName, effort.map(effortName) ?? ""].compactMap(\.first)
    return String(letters).lowercased()
  }

  /// A known `code: ` at the start of `draft`, with the length of the prefix including its spaces.
  static func prefix(of draft: String, among favorites: [Favorite]) -> (favorite: Favorite, length: Int)? {
    guard let colon = draft.firstIndex(of: ":") else { return nil }

    let code = draft[..<colon].lowercased()
    let rest = draft[draft.index(after: colon)...]
    guard !code.isEmpty, rest.first?.isWhitespace == true, let favorite = favorites.first(where: { $0.code == code }) else { return nil }

    let spaces = rest.prefix { $0.isWhitespace && !$0.isNewline }
    return (favorite, draft.distance(from: draft.startIndex, to: spaces.endIndex))
  }
}

/// The favorites every window shows, in order, kept in UserDefaults.
@MainActor @Observable
final class FavoriteStore {
  static let shared = FavoriteStore()
  private static let key = "Favorites"

  var favorites: [Favorite] {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(favorites), forKey: Self.key) }
  }

  private init() {
    guard let data = UserDefaults.standard.data(forKey: Self.key) else {
      favorites = []
      return
    }

    do {
      favorites = try JSONDecoder().decode([Favorite].self, from: data)
    } catch {
      log.error("Saved favorites unreadable, starting with none: \(error)")
      favorites = []
    }
  }

  /// Saves a pair that is not a favorite yet, with its default code unless another favorite has it.
  func add(model: InitializeInfo.Model, effort: String?) {
    guard !favorites.contains(where: { $0.model == model.value && $0.effort == effort }) else { return }

    let code = Favorite.defaultCode(model: model, effort: effort)
    favorites.append(Favorite(model: model.value, effort: effort, code: favorites.contains { $0.code == code } ? "" : code))
  }

  /// Sets a code made of letters that no other favorite uses. Returns false and changes nothing otherwise.
  func setCode(_ code: String, at index: Int) -> Bool {
    let code = code.lowercased()
    let others = favorites.indices.filter { $0 != index }.map { favorites[$0].code }
    guard code.allSatisfy(\.isLetter), code.isEmpty || !others.contains(code) else { return false }

    favorites[index].code = code
    return true
  }
}
