import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Observation

/// A model and effort saved to pick again in one click, from the conversation's settings or the Favorites menu.
public struct Favorite: Codable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`, so it follows that model's latest version.
  public var model: String
  /// Nil for a model without effort levels.
  public var effort: String?

  public enum Problem: Equatable {
    case missingModel, missingEffort
  }

  public func title(among models: [InitializeInfo.Model]) -> String {
    // A model the CLI no longer lists has only its alias, such as `fable`.
    let name = models.model(value: model)?.displayName ?? model.capitalized
    guard let effort else { return name }

    return name + " " + effortName(effort)
  }

  /// Whether a session running the resolved `model` id at `effort` already runs this favorite.
  public func isApplied(model id: String?, effort level: String?, among models: [InitializeInfo.Model]) -> Bool {
    guard let info = models.model(value: model) else { return false }

    return info.resolvedID == id && effort == level
  }

  /// Why the session cannot apply this favorite, or nil when it can.
  public func problem(among models: [InitializeInfo.Model]) -> Problem? {
    guard let info = models.model(value: model) else { return .missingModel }
    guard let effort else { return nil }

    return info.supportedEffortLevels?.contains(effort) == true ? nil : .missingEffort
  }

  public init(model: String, effort: String? = nil) {
    self.model = model
    self.effort = effort
  }
}

/// The favorites every window shows, in order, kept in UserDefaults.
@MainActor @Observable
public final class FavoriteStore {
  public static let shared = FavoriteStore()
  private static let key = "Favorites"

  public var favorites: [Favorite] {
    didSet {
      do {
        UserDefaults.standard.set(try JSONEncoder().encode(favorites), forKey: Self.key)
      } catch {
        log.error("Favorites not saved: \(error.localizedDescription, privacy: .public)")
      }
    }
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
  public func add(model: InitializeInfo.Model, effort: String?) {
    guard !favorites.contains(where: { $0.model == model.value && $0.effort == effort }) else { return }

    favorites.append(Favorite(model: model.value, effort: effort))
  }
}
