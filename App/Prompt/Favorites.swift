import ClaudeEngine
import Foundation
import Observation

/// A model and effort saved to pick again in one click, from the conversation's settings or the Favorites menu.
struct Favorite: Codable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`, so it follows that model's latest version.
  var model: String
  /// Nil for a model without effort levels.
  var effort: String?

  enum Problem: Equatable {
    case missingModel, missingEffort
  }

  func title(among models: [InitializeInfo.Model]) -> String {
    // A model the CLI no longer lists has only its alias, such as `fable`.
    let name = models.first { $0.value == model }?.displayName ?? model.capitalized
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

  /// Saves a pair that is not a favorite yet.
  func add(model: InitializeInfo.Model, effort: String?) {
    guard !favorites.contains(where: { $0.model == model.value && $0.effort == effort }) else { return }

    favorites.append(Favorite(model: model.value, effort: effort))
  }
}
