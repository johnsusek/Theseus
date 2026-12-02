import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// A conversation's favorites: the menu items that pick, save and edit them, and the prompt's prefix codes.
extension ConversationController {
  private var favorites: [Favorite] { FavoriteStore.shared.favorites }

  /// The favorites a draft can start with the code of, and their chip titles. None before `initialize` answers.
  func favoritePrefixes() -> [Favorite: String] {
    let usable = favorites.filter { !$0.code.isEmpty && $0.problem(among: models) == nil }
    return Dictionary(usable.map { ($0, $0.title(among: models)) }) { first, _ in first }
  }

  /// Session > Favorites: each favorite, the first nine on Command-1 to Command-9, then Save and Edit.
  func favoriteMenuItems() -> [NSMenuItem] {
    let items = favoriteItems()

    for (index, item) in items.prefix(9).enumerated() { item.keyEquivalent = String(index + 1) }

    return items + [.separator(), saveFavoriteItem(), editFavoritesItem()]
  }

  /// The favorites under their own header, for a menu that lists other picks after them. Empty without favorites.
  func favoriteSection() -> [NSMenuItem] {
    let items = favoriteItems()
    return items.isEmpty ? [] : [.sectionHeader(title: String(localized: .favoritesMenu))] + items + [.separator()]
  }

  /// One item per favorite, picked by its tag.
  func favoriteItems() -> [NSMenuItem] {
    return favorites.enumerated().map { index, favorite in
      let item = NSMenuItem(title: favorite.title(among: models), action: #selector(pickFavorite(_:)), keyEquivalent: "")
      item.target = self
      item.tag = index
      return item
    }
  }

  func saveFavoriteItem() -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: .favoritesSave), action: #selector(saveFavorite(_:)), keyEquivalent: "")
    item.target = self
    return item
  }

  func editFavoritesItem() -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: .favoritesEdit), action: #selector(editFavorites(_:)), keyEquivalent: "")
    item.target = self
    return item
  }

  @objc func pickFavorite(_ sender: NSMenuItem) {
    guard favorites.indices.contains(sender.tag) else { return }

    let favorite = favorites[sender.tag]
    change(String(localized: .favoritesApplyFailed)) { $0.model = favorite.model; $0.effort = favorite.effort } with: { try await $0.apply(favorite) }
  }

  /// Saves the session's model and effort. The `default` entry names no model of its own, so the favorite keeps the model it resolves to.
  @objc func saveFavorite(_ sender: Any?) {
    guard let info = pickedModel else { return }

    let model = info.value == "default" ? models.first { $0.value != "default" && $0.resolvedModel == info.resolvedModel } ?? info : info
    FavoriteStore.shared.add(model: model, effort: model.supportedEffortLevels?.isEmpty == false ? pickedEffort : nil)
  }

  @objc func editFavorites(_ sender: Any?) {
    guard let window else { return }

    FavoritesEditor.show(on: window, models: models)
  }

  /// Checks the favorite in force and disables the ones the session cannot apply. Nil for items that are not about favorites.
  func validateFavorite(_ menuItem: NSMenuItem, canPick: Bool) -> Bool? {
    let models = models
    let modelId = pickedModel.map { $0.resolvedModel ?? $0.value }
    let applied = favorites.firstIndex { $0.isApplied(model: modelId, effort: pickedEffort, among: models) }

    switch menuItem.action {
    case #selector(pickFavorite(_:)):
      guard favorites.indices.contains(menuItem.tag) else { return false }

      let problem = favorites[menuItem.tag].problem(among: models)
      menuItem.state = menuItem.tag == applied ? .on : .off
      menuItem.toolTip = problem.map(problemText) ?? (favorites[menuItem.tag].code.isEmpty ? nil : favorites[menuItem.tag].code + ":")
      return canPick && problem == nil
    case #selector(saveFavorite(_:)):
      return canPick && pickedModel != nil && applied == nil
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
