import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A conversation's model, effort, permission mode and fast mode in the prompt row and menus.
extension ConversationController {
  /// No process runs this conversation, so its picks are the settings its next launch passes.
  var awaitsLaunch: Bool { session?.live?.isRunning != true }
  /// The models to pick from: the running process's, else the list the last one reported.
  var models: [InitializeInfo.Model] { session?.live?.initializeInfo?.models ?? InitializeInfo.Model.lastReported }
  var pickedEffort: String? { awaitsLaunch ? session?.settings.effort : session?.live?.effort }
  private var pickedFast: Bool { awaitsLaunch ? session?.settings.fastMode == true : session?.live?.fastMode == true }
  private var pickedMode: PermissionMode? { awaitsLaunch ? session?.settings.permissionMode : session?.live?.permissionMode }
  private var pickedModelID: String? { awaitsLaunch ? session?.settings.model : session?.live?.model }
  private var displayedEffort: String? { held?.effort ?? pickedEffort }

  /// The model in force, or the one the next launch asks for.
  var pickedModel: InitializeInfo.Model? {
    guard awaitsLaunch else { return session?.live?.modelInfo }

    let modelID = pickedModelID
    return models.first { $0.value == modelID }
  }

  func wirePicks() {
    content.prompt.bar.menuItems = { [unowned self] in pullDownItems($0) }
  }

  /// A shortcode typed or pasted at the start of the draft applies at once and leaves the draft. The placeholder names
  /// what it picked. One the session cannot take yet stays in the draft for its send to apply.
  func takeShortcode() {
    guard canPick else { return }

    let models = models
    guard let (code, length) = Shortcode.prefix(of: content.prompt.draft, among: models, keeping: displayedEffort) else { return }

    let model = modelName(models.first { $0.value == code.model }, id: code.model, among: models)
    pick(code.favorite, failure: String(localized: .shortcodeApplyFailed))
    shortcodeEcho = code.effort.map { "\(model) \(effortName($0))" } ?? model
    content.prompt.consumePrefix(length)
    refresh()
  }

  /// Before launch the row shows what the settings saved, and a pick shows at once, ahead of the session taking it. A shortcode
  /// still in the draft shows the model and effort its send applies.
  func showPicks() {
    guard let session else { return }

    if let agent = session.agent { return content.prompt.bar.picks = agentPicks(agent, of: session) }

    guard session.owner == nil else { return content.prompt.bar.picks = nil }

    let models = models
    let displayedEffort = displayedEffort
    let code = Shortcode.prefix(of: content.prompt.draft, among: models, keeping: displayedEffort)?.shortcode
    let overrideID = code?.model ?? held?.model
    let model = if let overrideID { models.first { $0.value == overrideID } } else { pickedModel }
    let modelID = overrideID ?? pickedModelID
    let effort = code == nil ? displayedEffort : code?.effort
    let mode = held?.permissionMode ?? pickedMode

    let levels = model?.supportedEffortLevels ?? []
    var picks = PromptPicks(isBypass: mode == .bypassPermissions, canPick: canPick)

    picks.mode = mode.map { $0 == .bypassPermissions ? String(localized: .modeBypass) : modeName($0) } ?? (awaitsLaunch ? nil : String(localized: .conversationUnknownMode))
    picks.model = modelID.map { modelName(model, id: $0, among: models) }
    picks.effort = levels.isEmpty ? nil : effort.map(effortName)
    picks.isFast = held?.fastMode ?? pickedFast
    content.prompt.bar.picks = picks
  }

  /// What a subagent runs with, which it cannot change: the model its replies came from, or the one its Agent call asked for, or its
  /// parent's; the effort its Agent call asked for, or its parent's.
  private func agentPicks(_ agent: SessionAgent, of session: Session) -> PromptPicks {
    let root = session.agentRoot
    let call = root?.transcript.toolCall(agent.toolUseId)
    let replied = session.transcript.messages.reversed().lazy.compactMap { message -> String? in
      guard case .assistant(let reply) = message.kind else { return nil }

      return reply.message.model
    }.first
    let modelId = replied ?? call?.input["model"]?.string ?? root?.live?.model ?? root?.settings.model
    let effort = call?.input["effort"]?.string ?? root?.live?.effort ?? root?.settings.effort
    let model = modelId.flatMap { id in models.first { $0.value == id || $0.resolvedModel == id } }

    return PromptPicks(model: modelId.map { modelName(model, id: $0, among: models) }, effort: effort.map(effortName))
  }

  /// The Model pull-down leads with the favorites, then the models and Fast Mode, and ends with saving and editing favorites; the
  /// others list what the Conversation menu does.
  private func pullDownItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard kind == .model else { return menuItems(kind) }

    let favorites = favoriteItems()
    let header = favorites.isEmpty ? [] : [NSMenuItem.sectionHeader(title: String(localized: .favoritesMenu))] + favorites + [.separator()]
    let fast = pickItem(String(localized: .menuConversationFastMode), #selector(toggleFastMode(_:)), nil)
    return header + menuItems(.model) + [.separator(), fast, .separator()] + favoriteEditItems()
  }

  /// The entry the session's model shows as: for the CLI's `default`, the listed model it resolves to.
  var shownModel: InitializeInfo.Model? { pickedModel.flatMap { models.shown(for: $0) } }

  /// The items of a session menu in the menu bar. `validateMenuItem` checks the current one.
  func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard session != nil else { return [] }

    func modelItem(_ model: InitializeInfo.Model) -> NSMenuItem {
      let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
      item.toolTip = model.description
      return item
    }

    switch kind {
    case .model:
      let models = models
      let current = models.current.map(modelItem)
      let older = models.older
      guard !older.isEmpty else { return current }

      let other = NSMenuItem(title: String(localized: .conversationSettingsOtherModels), action: nil, keyEquivalent: "")
      other.submenu = NSMenu()
      other.submenu?.items = older.map(modelItem)
      return current + [.separator(), other]
    case .effort:
      return (pickedModel?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      var modes: [PermissionMode] = [.default, .acceptEdits, .plan]

      if pickedModel?.supportsAutoMode == true { modes.append(.auto) }

      // The CLI refuses bypassPermissions in a session launched without the flag Settings adds.
      if GeneralSettings.shared.allowsBypassPermissions { modes.append(.bypassPermissions) }

      return modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .favorites:
      return favoriteItems() + [.separator()] + favoriteEditItems()
    }
  }

  /// An item that picks `value` in this conversation, whichever window is key when it is chosen.
  func pickItem(_ title: String, _ action: Selector, _ value: String?) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = value
    return item
  }

  @objc func pickModel(_ sender: NSMenuItem) {
    guard let value = sender.representedObject as? String else { return }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  @objc func pickEffort(_ sender: NSMenuItem) {
    guard let level = sender.representedObject as? String else { return }

    change(String(localized: .conversationEffortFailed)) { $0.effort = level } with: { try await $0.setEffort(level) }
  }

  /// A mode picked for a new conversation is what the next one starts in; one picked partway through, say Plan for one question, is not.
  @objc func pickPermissionMode(_ sender: NSMenuItem) {
    guard let mode = (sender.representedObject as? String).map(PermissionMode.init(rawValue:)) else { return }

    change(String(localized: .conversationModeFailed), remembers: isBlank) { $0.permissionMode = mode } with: { try await $0.setPermissionMode(mode) }
  }

  @objc func toggleFastMode(_ sender: Any?) {
    let isOn = !pickedFast
    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  func validatePick(_ menuItem: NSMenuItem) -> Bool? {
    let pick = menuItem.representedObject as? String
    let canPick = canPick

    if let valid = validateFavorite(menuItem, canPick: canPick) { return valid }

    switch menuItem.action {
    case #selector(pickModel(_:)):
      menuItem.state = pick == shownModel?.value ? .on : .off
      return canPick
    case #selector(pickEffort(_:)):
      menuItem.state = pick == pickedEffort ? .on : .off
      return canPick
    case #selector(pickPermissionMode(_:)):
      menuItem.state = pick == pickedMode?.rawValue ? .on : .off
      return canPick
    case #selector(toggleFastMode(_:)):
      // A model without fast mode can still turn off the flag an earlier model set.
      menuItem.state = pickedFast ? .on : .off
      return canPick && (pickedFast || pickedModel?.supportsFastMode == true)
    default:
      return nil
    }
  }
}
