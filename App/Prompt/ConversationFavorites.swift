import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A conversation's favorites: the menu items that pick, save and edit them.
extension ConversationController {
  private var favorites: [Favorite] { FavoriteStore.shared.favorites }

  /// The place of the favorite the session already runs.
  private var appliedFavorite: Int? {
    let models = models
    let applied = pickState.applied(to: session, among: models)
    let modelID = applied.model.map { $0.resolvedModel ?? $0.value }
    return favorites.firstIndex { $0.isApplied(model: modelID, effort: applied.settings.effort, among: models) }
  }

  var canSaveFavorite: Bool { canPick && appliedPicks.model != nil && appliedFavorite == nil }

  /// One item per favorite, picked by its tag, for Conversation > Favorites and the prompt's Model pull-down.
  func favoriteItems() -> [NSMenuItem] {
    let models = models
    return favorites.enumerated().map { index, favorite in
      let item = NSMenuItem(title: favorite.title(among: models), action: #selector(pickFavorite(_:)), keyEquivalent: "")
      item.target = self
      item.tag = index
      return item
    }
  }

  func favoriteEditItems() -> [NSMenuItem] {
    [pickItem(String(localized: .favoritesSave), #selector(saveFavorite(_:)), nil), pickItem(String(localized: .favoritesEdit), #selector(editFavorites(_:)), nil)]
  }

  @objc func pickFavorite(_ sender: NSMenuItem) {
    guard favorites.indices.contains(sender.tag) else { return }

    pick(favorites[sender.tag], failure: String(localized: .favoritesApplyFailed))
  }

  /// Applies a model and an effort together, for a favorite or a shortcode.
  func pick(_ favorite: Favorite, failure: String) {
    change(failure) { $0.model = favorite.model; $0.effort = favorite.effort } with: { try await $0.apply(favorite) }
  }

  /// Saves the session's model and effort. The `default` entry names no model of its own, so the favorite keeps the model it resolves to.
  @objc func saveFavorite(_ sender: Any?) {
    let models = models
    let applied = pickState.applied(to: session, among: models)
    guard let info = applied.model else { return }

    let model = models.shown(for: info) ?? info
    FavoriteStore.shared.add(model: model, effort: model.supportedEffortLevels?.isEmpty == false ? applied.settings.effort : nil)
  }

  @objc func editFavorites(_ sender: Any?) { app.settings.show(.favorites) }

  /// Checks the favorite in force and disables the ones the session cannot apply. Nil for items that are not about favorites.
  func validateFavorite(_ menuItem: NSMenuItem, canPick: Bool) -> Bool? {
    switch menuItem.action {
    case #selector(pickFavorite(_:)):
      guard favorites.indices.contains(menuItem.tag) else { return false }

      let problem = favorites[menuItem.tag].problem(among: models)
      menuItem.state = menuItem.tag == appliedFavorite ? .on : .off
      menuItem.subtitle = problem.map(problemText)
      return canPick && problem == nil
    case #selector(saveFavorite(_:)):
      return canSaveFavorite
    case #selector(editFavorites(_:)):
      return !favorites.isEmpty
    default:
      return nil
    }
  }

  private func problemText(_ problem: Favorite.Problem) -> String {
    switch problem {
    case .missingModel: String(localized: .favoritesMissingModel)
    case .missingEffort: String(localized: .favoritesMissingEffort)
    }
  }
}

extension LiveSession {
  /// The model first, since a model change can reset the effort.
  func apply(_ favorite: Favorite) async throws {
    try await setModel(favorite.model)

    if let effort = favorite.effort { try await setEffort(effort) }
  }
}
