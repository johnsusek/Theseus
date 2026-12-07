import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// A conversation's favorites: the menu items that pick, save and edit them, and what the settings popover shows of them.
extension ConversationController {
  private var favorites: [Favorite] { FavoriteStore.shared.favorites }

  /// The place of the favorite the session already runs.
  private var appliedFavorite: Int? {
    let models = models
    let modelId = pickedModel.map { $0.resolvedModel ?? $0.value }
    return favorites.firstIndex { $0.isApplied(model: modelId, effort: pickedEffort, among: models) }
  }

  var canSaveFavorite: Bool { canPick && pickedModel != nil && appliedFavorite == nil }

  /// Session > Favorites: one item per favorite, picked by its tag, then Save and Edit.
  func favoriteMenuItems() -> [NSMenuItem] {
    let models = models
    let items = favorites.enumerated().map { index, favorite in
      let item = NSMenuItem(title: favorite.title(among: models), action: #selector(pickFavorite(_:)), keyEquivalent: "")
      item.target = self
      item.tag = index
      return item
    }

    return items + [.separator(), pickItem(String(localized: .favoritesSave), #selector(saveFavorite(_:)), nil), pickItem(String(localized: .favoritesEdit), #selector(editFavorites(_:)), nil)]
  }

  /// The favorites as the settings popover lists them, each with why the session cannot apply it.
  func favoriteChoices() -> [ConversationSettings.FavoriteChoice] {
    let models = models
    return favorites.enumerated().map { index, favorite in
      ConversationSettings.FavoriteChoice(id: index, title: favorite.title(among: models), model: favorite.model, effort: favorite.effort, problem: favorite.problem(among: models).map(problemText))
    }
  }

  @objc func pickFavorite(_ sender: NSMenuItem) { pickFavorite(at: sender.tag) }

  func pickFavorite(at index: Int) {
    guard favorites.indices.contains(index) else { return }

    pick(favorites[index], failure: String(localized: .favoritesApplyFailed))
  }

  /// Applies a model and an effort together, for a favorite or a shortcode.
  func pick(_ favorite: Favorite, failure: String) {
    change(failure) { $0.model = favorite.model; $0.effort = favorite.effort } with: { try await $0.apply(favorite) }
  }

  /// Saves the session's model and effort. The `default` entry names no model of its own, so the favorite keeps the model it resolves to.
  @objc func saveFavorite(_ sender: Any?) {
    guard let info = pickedModel else { return }

    let model = shownModel ?? info
    FavoriteStore.shared.add(model: model, effort: model.supportedEffortLevels?.isEmpty == false ? pickedEffort : nil)
  }

  @objc func editFavorites(_ sender: Any?) {
    guard let window else { return }

    FavoritesEditor.show(on: window, models: models)
  }

  /// Checks the favorite in force and disables the ones the session cannot apply. Nil for items that are not about favorites.
  func validateFavorite(_ menuItem: NSMenuItem, canPick: Bool) -> Bool? {
    switch menuItem.action {
    case #selector(pickFavorite(_:)):
      guard favorites.indices.contains(menuItem.tag) else { return false }

      let problem = favorites[menuItem.tag].problem(among: models)
      menuItem.state = menuItem.tag == appliedFavorite ? .on : .off
      menuItem.toolTip = problem.map(problemText)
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
