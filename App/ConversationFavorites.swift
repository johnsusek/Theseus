import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// A conversation's favorites: the menu items that pick, save and edit them, and the prompt's prefix codes.
extension ConversationController {
  private var favorites: [Favorite] { FavoriteStore.shared.favorites }

  /// The favorites a draft can start with the code of, and their chip titles. None before `initialize` answers.
  func favoritePrefixes(_ live: LiveSession) -> [Favorite: String] {
    guard let models = live.initializeInfo?.models else { return [:] }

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
    let models = session?.live?.initializeInfo?.models ?? []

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
    guard let live = session?.live, let info = live.modelInfo else { return }

    let models = live.initializeInfo?.models ?? []
    let model = info.value == "default" ? models.first { $0.value != "default" && $0.resolvedModel == info.resolvedModel } ?? info : info
    FavoriteStore.shared.add(model: model, effort: model.supportedEffortLevels?.isEmpty == false ? live.effort : nil)
  }

  @objc func editFavorites(_ sender: Any?) {
    guard let window else { return }

    FavoritesEditor.show(on: window, models: session?.live?.initializeInfo?.models ?? [])
  }

  /// Checks the favorite in force and disables the ones the session cannot apply. Nil for items that are not about favorites.
  func validateFavorite(_ menuItem: NSMenuItem, canPick: Bool) -> Bool? {
    let live = session?.live
    let models = live?.initializeInfo?.models ?? []
    let applied = favorites.firstIndex { $0.isApplied(model: live?.model, effort: live?.effort, among: models) }

    switch menuItem.action {
    case #selector(pickFavorite(_:)):
      guard favorites.indices.contains(menuItem.tag) else { return false }

      let problem = favorites[menuItem.tag].problem(among: models)
      menuItem.state = menuItem.tag == applied ? .on : .off
      menuItem.toolTip = problem.map(problemText) ?? (favorites[menuItem.tag].code.isEmpty ? nil : favorites[menuItem.tag].code + ":")
      return canPick && problem == nil
    case #selector(saveFavorite(_:)):
      return canPick && live?.modelInfo != nil && applied == nil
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

func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
  let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
  item.submenu = NSMenu(title: title)
  item.submenu?.items = items
  return item
}
