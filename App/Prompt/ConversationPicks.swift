import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A conversation's model, effort, permission mode and fast mode in the prompt row and menus.
extension ConversationController {
  /// No process runs this conversation, so its picks are the settings its next launch passes.
  var awaitsLaunch: Bool { session?.live?.isRunning != true }
  /// The Claude models to pick from: the running process's, else the list the last one reported. A custom-model process reports
  /// its aliases resolved to the server's model, so its conversation lists the last Claude ones.
  var models: [InitializeInfo.Model] {
    guard session?.customModel == nil else { return InitializeInfo.Model.lastReported }

    return session?.live?.initializeInfo?.models ?? InitializeInfo.Model.lastReported
  }
  var appliedPicks: ConversationPickState.Values { pickState.applied(to: session, among: models) }
  /// A conversation can move between Claude and a custom model until its first prompt, since its process starts over with nothing lost.
  /// One whose start failed has no session, and can move too.
  var canSwitchProvider: Bool { (canPick || conversation.startFailed) && isBlank && sent.isEmpty }
  /// The custom model the session runs on, or the one a failed start was for.
  private var pickedCustomModel: CustomModelRef? { session?.customModel ?? conversation.customModel }

  /// The CLI's switch to another model while it holds, the pick that undoes it (the session's own when it names the model switched
  /// from) and the title of the item that makes that pick.
  var modelFallback: (fallback: ModelFallback, value: String, title: String)? {
    guard let session, session.customModel == nil, let fallback = session.modelFallback else { return nil }

    let models = models
    let model = models.model(applied: fallback.original, preferredValue: session.settings.model)
    return (fallback, model?.value ?? fallback.original, switchBackTitle(modelName(model, id: fallback.original, among: models)))
  }

  func wirePicks() {
    content.prompt.bar.menuItems = { [unowned self] in pullDownItems($0) }
    content.prompt.bar.modelMenuOpened = { [unowned self] in CustomModelMenu.opened($0, for: self) }
  }

  /// Whether the session menu has items, without building the Model menu's server sections.
  func hasMenuItems(_ kind: SessionMenu) -> Bool {
    guard kind != .model else { return session != nil || canSwitchProvider }

    return !menuItems(kind).isEmpty
  }

  /// A shortcode typed or pasted at the start of the draft applies at once and leaves the draft. One the session cannot take yet
  /// stays in the draft for its send to apply. Until the first prompt, a code can also move the conversation between Claude and a
  /// custom model, starting its process over as the model menu does. Returns the code it leaves in the draft; taking one edits the
  /// draft, whose own change reads what follows it. Custom models' codes, which read the server lists, count while a code could
  /// switch to one, and on `sending` in any blank conversation, so a send holds back a code it cannot take yet.
  @discardableResult
  func takeShortcode(sending: Bool = false) -> (shortcode: Shortcode, length: Int)? {
    let current = pickedCustomModel
    let switches = canSwitchProvider
    guard let match = draftShortcode(custom: switches || (sending && isBlank && sent.isEmpty)) else { return nil }
    guard canPick || switches, current == nil || switches, match.shortcode.customModel == nil || switches else { return match }

    let code = match.shortcode.keeping(pickState.displayedEffort(pickState.applied(to: session, among: models).settings.effort), among: models)

    if let ref = code.customModel {
      content.prompt.consumePrefix(match.length)

      if ref != current { switchProvider(to: ref) }
    } else if current != nil || session == nil {
      content.prompt.consumePrefix(match.length)
      SessionSettings.lastChosen.model = code.model

      if let effort = code.effort { SessionSettings.lastChosen.effort = effort }

      switchProvider(to: nil)
    } else {
      pick(code)
      content.prompt.consumePrefix(match.length)
    }

    refresh()
    return nil
  }

  /// The shortcode the draft starts with and the length of its prefix; a model-only code keeps no effort here. `custom` adds the
  /// custom models' codes, which reads the server lists.
  func draftShortcode(custom: Bool = false) -> (shortcode: Shortcode, length: Int)? {
    let draft = content.prompt.draft
    // Read on every keystroke, so codes are matched only once the draft starts with a word ending in a colon.
    guard draft.prefix(while: { !$0.isWhitespace }).hasSuffix(":") else { return nil }

    return Shortcode.prefix(of: draft, among: models, custom: custom ? cachedCustomModels : [])
  }

  /// Every server's last fetched models, in Settings order, which the model menu also lists.
  private var cachedCustomModels: [CustomModelRef] {
    let store = app.workspace.modelServers

    do {
      return try store.servers().flatMap { server in try (store.cachedModels(of: server.id) ?? []).map { CustomModelRef(serverId: server.id, modelId: $0.id) } }
    } catch {
      log.error("Custom models not read for shortcodes: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Applies a shortcode's model and effort together.
  func pick(_ code: Shortcode) {
    change(String(localized: .shortcodeApplyFailed)) { $0.model = code.model; $0.effort = code.effort } with: { try await $0.apply(code) }
  }

  /// Before launch the row shows what the settings saved, and a pick shows at once, ahead of the session taking it. A shortcode
  /// still in the draft, `code`, shows the model and effort its send applies.
  func showPicks(_ code: Shortcode?) {
    guard let session else {
      // A failed start leaves no session, so the row keeps the custom model it failed on, for the next send to retry or a pick to change.
      guard conversation.startFailed, let customModel = conversation.customModel else { return }

      return content.prompt.bar.picks = PromptPicks(model: customModel.modelId, canPick: true, hidesPlan: true)
    }

    if let agent = session.agent { return content.prompt.bar.picks = agentPicks(agent, of: session) }

    guard session.owner == nil else { return content.prompt.bar.picks = nil }

    let models = models
    let applied = pickState.applied(to: session, among: models)
    let (settings, model) = pickState.displayed(applied, among: models, code: code)
    let mode = settings.permissionMode

    let levels = model?.supportedEffortLevels ?? []
    var picks = PromptPicks(isBypass: mode == .bypassPermissions, canPick: canPick)

    picks.mode = mode.map { $0 == .bypassPermissions ? String(localized: .modeBypass) : modeName($0) } ?? (awaitsLaunch ? nil : String(localized: .conversationUnknownMode))
    picks.model = settings.model.map { modelName(model, id: $0, among: models) }
    picks.effort = levels.isEmpty ? nil : settings.effort.map(effortName)
    picks.isFast = settings.fastMode == true
    picks.isFable = settings.model?.localizedCaseInsensitiveContains("fable") == true
    picks.fallback = modelFallback?.fallback.reason

    if let custom = session.customModel {
      picks.model = custom.modelId
      picks.effort = nil
      picks.isFast = false
      picks.isFable = false
      picks.locksModel = !canSwitchProvider
      picks.hidesPlan = true

      // Its launch swaps Auto for Default.
      if mode == .auto { picks.mode = modeName(.default) }
    }

    // An app's conversations run in a mode the app fixes.
    if case .appPanel = host.style { picks.mode = nil }

    content.prompt.bar.picks = picks
  }

  /// What a subagent runs with, which it cannot change: the model its replies came from, or the one its Agent call asked for, or its
  /// parent's; the effort its Agent call asked for, or its parent's.
  private func agentPicks(_ agent: SessionAgent, of session: Session) -> PromptPicks {
    let root = session.agentRoot
    let call = root?.transcript.toolCall(agent.toolUseId)
    let modelId = session.transcript.lastReply()?.reply.message.model ?? call?.input["model"]?.string ?? root?.live?.model ?? root?.settings.model
    let effort = call?.input["effort"]?.string ?? root?.live?.effort ?? root?.settings.effort
    let model = modelId.flatMap { models.model(matching: $0) }

    return PromptPicks(model: modelId.map { modelName(model, id: $0, among: models) }, effort: effort.map(effortName), isFable: modelId?.localizedCaseInsensitiveContains("fable") == true)
  }

  /// The Model pull-down lists the models, then Fast Mode for Claude; the others list what the Conversation menu does.
  private func pullDownItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard kind == .model, session != nil, session?.customModel == nil else { return menuItems(kind) }

    let fast = pickItem(String(localized: .menuConversationFastMode), #selector(toggleFastMode(_:)), nil)
    return menuItems(.model) + [.separator(), fast]
  }

  /// The items of a session menu in the menu bar. `validateMenuItem` checks the current one.
  func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard session != nil || kind == .model && canSwitchProvider else { return [] }

    func modelItem(_ model: InitializeInfo.Model) -> NSMenuItem {
      let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
      item.toolTip = model.description
      return item
    }

    switch kind {
    case .model:
      let models = models
      let back = modelFallback.map { [pickItem($0.title, #selector(switchBackModel(_:)), nil), .separator()] } ?? []
      let current = back + models.current.map(modelItem)
      let older = models.older
      let custom = CustomModelMenu.items(for: self)
      guard !older.isEmpty else { return current + custom }

      let other = NSMenuItem(title: String(localized: .conversationSettingsOtherModels), action: nil, keyEquivalent: "")
      other.submenu = NSMenu()
      other.submenu?.items = older.map(modelItem)
      return current + [.separator(), other] + custom
    case .effort:
      guard session?.customModel == nil else { return [] }

      return (appliedPicks.model?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      var modes: [PermissionMode] = [.default, .acceptEdits, .plan]

      // Auto mode's safety check runs on Claude, which a custom model's launch points away from, so the CLI refuses its calls.
      if session?.customModel == nil && appliedPicks.model?.supportsAutoMode == true { modes.append(.auto) }

      // The CLI refuses bypassPermissions in a session launched without the flag Settings adds.
      if GeneralSettings.shared.allowsBypassPermissions { modes.append(.bypassPermissions) }

      return modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .folder:
      return host.folderMenuItems(nil)
    case .transcript:
      guard let id = session?.id else { return [] }

      let picked = TranscriptLevels.shared.level(of: id)
      let levels: [(LocalizedStringResource, TranscriptLevel)] = [(.menuViewTranscriptNormal, .normal), (.menuViewTranscriptVerbose, .verbose), (.menuViewTranscriptEverything, .everything)]
      let items = levels.map { name, level in
        let item = pickItem(String(localized: name), #selector(pickTranscriptLevel(_:)), "\(level.rawValue)")
        item.state = level == content.transcript.level ? .on : .off
        return item
      }
      let reset = pickItem(String(localized: .promptTranscriptDefault), #selector(pickTranscriptLevel(_:)), nil)

      if picked == nil { reset.action = nil }

      return items + [.separator(), reset]
    }
  }

  /// The prompt row's transcript level, for this conversation alone. Use Default goes back to the project's level.
  @objc func pickTranscriptLevel(_ sender: NSMenuItem) {
    guard let id = session?.id else { return }

    TranscriptLevels.shared.set((sender.representedObject as? String).flatMap(Int.init).flatMap(TranscriptLevel.init), for: id)
  }

  /// An item that picks `value` in this conversation, whichever window is key when it is chosen.
  func pickItem(_ title: String, _ action: Selector, _ value: String?) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = value
    return item
  }

  /// A Claude model picked in a blank custom-model conversation starts its process over on Claude with that model.
  @objc func pickModel(_ sender: NSMenuItem) {
    guard let value = sender.representedObject as? String else { return }

    if session == nil || session?.customModel != nil {
      guard canSwitchProvider else { return }

      SessionSettings.lastChosen.model = value
      return switchProvider(to: nil)
    }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  /// Undoes the CLI's switch to another model, from the Model menu or the link on the CLI's notice.
  @objc func switchBackModel(_ sender: Any?) {
    guard let value = modelFallback?.value else { return }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  /// The CLI takes a custom model's server through its launch settings, so the blank conversation's process starts over on it.
  @objc func pickCustomModel(_ sender: NSMenuItem) {
    guard let picked = sender.representedObject as? CustomModelRef, canSwitchProvider, picked != session?.customModel || session == nil else { return }

    switchProvider(to: picked)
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
    let isOn = appliedPicks.settings.fastMode != true
    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  func change(_ failure: String, remembers: Bool = true, _ edit: @escaping (inout SessionSettings) -> Void, with apply: @escaping (LiveSession) async throws -> Void) {
    guard let session else { return }

    pickState.change(in: session, workspace: app.workspace, remembers: remembers, edit, apply: apply, changed: { self.showPicks(self.draftShortcode()?.shortcode) }) { error in
      self.report(error, as: failure)
    }
  }

  func validatePick(_ menuItem: NSMenuItem) -> Bool? {
    let pick = menuItem.representedObject as? String
    let canPick = canPick

    switch menuItem.action {
    case #selector(pickModel(_:)):
      guard session != nil, session?.customModel == nil else {
        menuItem.state = .off
        return canSwitchProvider
      }

      let models = models
      let applied = pickState.applied(to: session, among: models)
      menuItem.state = pick == applied.model.flatMap { models.shown(for: $0) }?.value ? .on : .off
      return canPick
    case #selector(switchBackModel(_:)):
      return canPick && modelFallback != nil
    case #selector(pickCustomModel(_:)):
      menuItem.state = menuItem.representedObject as? CustomModelRef == pickedCustomModel ? .on : .off
      return canSwitchProvider
    case #selector(pickEffort(_:)):
      menuItem.state = pick == appliedPicks.settings.effort ? .on : .off
      return canPick
    case #selector(pickPermissionMode(_:)):
      menuItem.state = pick == appliedPicks.settings.permissionMode?.rawValue ? .on : .off
      return canPick
    case #selector(toggleFastMode(_:)):
      // A model without fast mode can still turn off the flag an earlier model set.
      let applied = appliedPicks
      let pickedFast = applied.settings.fastMode == true
      menuItem.state = pickedFast ? .on : .off
      return canPick && session?.customModel == nil && (pickedFast || applied.model?.supportsFastMode == true)
    default:
      return nil
    }
  }
}

extension LiveSession {
  /// The model first, since a model change can reset the effort.
  func apply(_ code: Shortcode) async throws {
    try await setModel(code.model)

    if let effort = code.effort { try await setEffort(effort) }
  }
}
