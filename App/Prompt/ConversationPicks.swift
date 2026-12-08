import AppKit
import ClaudeEngine

/// What the prompt's row shows of a conversation's picks, and the menus its pull-downs open.
extension ConversationController {
  func wirePicks() {
    content.prompt.bar.menuItems = { [unowned self] in pullDownItems($0) }
  }

  /// A shortcode typed or pasted at the start of the draft applies at once and leaves the draft, and the Model and Effort titles
  /// pulse. One the session cannot take yet stays in the draft for its send to apply.
  func takeShortcode() {
    let draft = content.prompt.draft
    guard canPick, let match = Shortcode.prefix(of: draft, among: Shortcode.all(for: models)) else { return }

    pick(match.shortcode.keeping(held?.effort ?? pickedEffort, among: models).favorite, failure: String(localized: .shortcodeApplyFailed))
    content.prompt.consumePrefix(match.length)
    content.prompt.bar.pulse()
  }

  /// Before launch the row shows what the settings saved, and a pick shows at once, ahead of the session taking it. A shortcode
  /// still in the draft shows the model and effort its send applies.
  func showPicks() {
    guard let session else { return }

    guard session.owner == nil else { return content.prompt.bar.picks = nil }

    let models = models
    var model = pickedModel
    var modelId = awaitsLaunch ? session.settings.model : session.live?.model
    var effort = held?.effort ?? pickedEffort
    let mode = held?.permissionMode ?? pickedMode

    if let id = held?.model {
      modelId = id
      model = models.first { $0.value == id }
    }

    if let code = Shortcode.prefix(of: content.prompt.draft, among: Shortcode.all(for: models))?.shortcode.keeping(effort, among: models) {
      model = models.first { $0.value == code.model }
      modelId = code.model
      effort = code.effort
    }

    let levels = model?.supportedEffortLevels ?? []
    var picks = PromptPicks(isBypass: mode == .bypassPermissions, canPick: canPick)

    picks.mode = mode.map { $0 == .bypassPermissions ? String(localized: .modeBypass) : modeName($0) } ?? (awaitsLaunch ? nil : String(localized: .conversationUnknownMode))
    picks.model = modelId.map { modelName(model, id: $0, among: models) }
    picks.effort = levels.isEmpty ? nil : effort.map(effortName)
    picks.isFast = held?.fastMode ?? pickedFast
    content.prompt.bar.picks = picks
  }

  /// The Model pull-down leads with the favorites, then the models and Fast Mode, and ends with saving and editing favorites; the
  /// others list what the Session menu does.
  private func pullDownItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard kind == .model else { return menuItems(kind) }

    let favorites = favoriteItems()
    let header = favorites.isEmpty ? [] : [NSMenuItem.sectionHeader(title: String(localized: .favoritesMenu))] + favorites + [.separator()]
    let fast = NSMenuItem(title: String(localized: .menuSessionFastMode), action: #selector(toggleFastMode(_:)), keyEquivalent: "")
    fast.target = self
    return header + menuItems(.model) + [.separator(), fast, .separator()] + favoriteEditItems()
  }
}
