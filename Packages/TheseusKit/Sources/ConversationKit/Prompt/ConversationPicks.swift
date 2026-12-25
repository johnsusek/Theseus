import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A conversation's model, effort, permission mode and fast mode in the prompt row and menus.
extension ConversationController {
  func wirePicks() {
    content.prompt.bar.menuItems = { [unowned self] in pullDownItems($0) }
    content.prompt.bar.modelMenuOpened = { [unowned self] in host.modelServers.fetchAll() }
  }

  /// Whether the session menu has items, without building the Model menu's server sections.
  package func hasMenuItems(_ kind: SessionMenu) -> Bool {
    guard kind != .model else { return session != nil || conversation.canSwitchProvider }

    return !menuItems(kind).isEmpty
  }

  /// A shortcode typed or pasted at the start of the draft applies at once and leaves the draft. One the session cannot take yet
  /// stays in the draft for its send to apply. Until the first prompt, a code can also move the conversation between Claude and a
  /// custom model, starting its process over as the model menu does. Returns the code it leaves in the draft; taking one edits the
  /// draft, whose own change reads what follows it. Custom models' codes, which read the server lists, count while a code could
  /// switch to one, and on `sending` in any blank conversation, so a send holds back a code it cannot take yet.
  @discardableResult
  func takeShortcode(sending: Bool = false) -> (shortcode: Shortcode, length: Int)? {
    let current = conversation.pickedCustomModel
    let switches = conversation.canSwitchProvider
    guard let match = draftShortcode(custom: switches || (sending && isBlank && sent.isEmpty)) else { return nil }
    guard conversation.canPick || switches, current == nil || switches, match.shortcode.customModel == nil || switches else { return match }

    let models = conversation.models
    let pickState = conversation.pickState
    let code = match.shortcode.keeping(pickState.displayedEffort(pickState.applied(to: session, among: models).settings.effort), among: models)

    if let ref = code.customModel {
      content.prompt.consumePrefix(match.length)

      if ref != current { switchProvider(to: ref) }
    } else if current != nil || session == nil {
      content.prompt.consumePrefix(match.length)
      ConversationPickState.remember { settings in
        settings.model = code.model

        if let effort = code.effort { settings.effort = effort }
      }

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

    return Shortcode.prefix(of: draft, among: conversation.models, custom: custom ? host.modelServers.listedModels : [])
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

    let models = conversation.models
    let applied = conversation.pickState.applied(to: session, among: models)
    let (settings, model) = conversation.pickState.displayed(applied, among: models, code: code)
    let mode = settings.permissionMode

    let levels = model?.supportedEffortLevels ?? []
    var picks = PromptPicks(canPick: conversation.canPick)

    picks.mode = mode.map(modeName) ?? (conversation.awaitsLaunch ? nil : String(localized: .conversationUnknownMode))
    picks.model = settings.model.map { modelName(model, id: $0, among: models) }
    picks.effort = levels.isEmpty ? nil : settings.effort.map(effortName)
    picks.isFast = settings.fastMode == true
    picks.isFable = settings.model?.localizedCaseInsensitiveContains("fable") == true
    picks.fallback = conversation.modelFallback?.fallback.reason

    if let custom = session.customModel {
      picks.model = custom.modelId
      picks.effort = nil
      picks.isFast = false
      picks.isFable = false
      picks.locksModel = !conversation.canSwitchProvider
      picks.hidesPlan = true

      // Its launch swaps Auto for Default.
      if mode == .auto { picks.mode = modeName(.default) }
    }

    // A host can fix the mode, as an applet's panel does.
    if !host.picksMode { picks.mode = nil }

    content.prompt.bar.picks = picks
  }

  /// What a subagent runs with, which it cannot change: the model its replies came from, or the one its Agent call asked for, or its
  /// parent's; the effort its Agent call asked for, or its parent's.
  private func agentPicks(_ agent: SessionAgent, of session: Session) -> PromptPicks {
    let models = conversation.models
    let root = session.agentRoot
    let call = root?.transcript.toolCall(agent.toolUseId)
    let modelId = session.transcript.lastReply()?.reply.message.model ?? call?.input["model"]?.string ?? root?.live?.applied.model ?? root?.settings.model
    let effort = call?.input["effort"]?.string ?? root?.live?.applied.effort ?? root?.settings.effort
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
  package func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard session != nil || kind == .model && conversation.canSwitchProvider else { return [] }

    func modelItem(_ model: InitializeInfo.Model) -> NSMenuItem {
      let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
      item.toolTip = model.description
      return item
    }

    switch kind {
    case .model:
      let models = conversation.models
      let back = conversation.modelFallback.map { [pickItem($0.title, #selector(switchBackModel(_:)), nil), .separator()] } ?? []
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

      return (conversation.appliedPicks.model?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      var modes: [PermissionMode] = [.default, .acceptEdits, .plan]

      // Auto mode's safety check runs on Claude, which a custom model's launch points away from, so the CLI refuses its calls.
      if session?.customModel == nil && conversation.appliedPicks.model?.supportsAutoMode == true { modes.append(.auto) }

      return modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .folder:
      return host.folderMenuItems ?? []
    case .transcript:
      guard let session else { return [] }

      let picked = session.transcriptLevel
      let levels: [(LocalizedStringResource, TranscriptLevel)] = [(.menuViewTranscriptNormal, .normal), (.menuViewTranscriptVerbose, .verbose), (.menuViewTranscriptEverything, .everything)]
      let items = levels.map { name, level in
        let item = pickItem(String(localized: name), #selector(pickTranscriptLevel(_:)), "\(level.rawValue)")
        item.state = level == content.transcript.level ? .on : .off
        return item
      }
      let reset = pickItem(String(localized: .promptTranscriptDefault), #selector(pickTranscriptLevel(_:)), nil)

      if picked == nil { reset.action = nil }

      return items + [.separator(), reset]
    case .lens:
      return TranscriptLens.allCases.map { pickItem($0.title, #selector(pickLens(_:)), $0.rawValue) }
    }
  }

  /// The prompt row's Lens pull-down.
  @objc func pickLens(_ sender: NSMenuItem) {
    guard let lens = (sender.representedObject as? String).flatMap(TranscriptLens.init) else { return }

    setLens(lens)
  }

  /// The prompt row's transcript level, for this conversation alone. Use Default goes back to the project's level.
  @objc func pickTranscriptLevel(_ sender: NSMenuItem) {
    guard let session else { return }

    do {
      try host.workspace.setTranscriptLevel((sender.representedObject as? String).flatMap(Int.init), of: session)
    } catch {
      report(error, as: String(localized: .conversationTranscriptLevelFailed))
    }
  }

  /// Moves this conversation to the next transcript level, back to Normal after Everything. Landing on the project's level drops
  /// the conversation's own pick, so it follows View > Transcript again. Counts from the saved level, which the transcript takes
  /// on a later pass, so repeated presses advance.
  @objc package func pickNextTranscriptLevel(_ sender: Any?) {
    guard let session else { return }

    let projectLevel = host.transcriptLevel(in: project)
    let current = session.transcriptLevel.flatMap(TranscriptLevel.init) ?? projectLevel
    let next = TranscriptLevel(rawValue: current.rawValue + 1) ?? .normal

    do {
      try host.workspace.setTranscriptLevel(next == projectLevel ? nil : next.rawValue, of: session)
    } catch {
      report(error, as: String(localized: .conversationTranscriptLevelFailed))
    }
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
      guard conversation.canSwitchProvider else { return }

      ConversationPickState.remember { $0.model = value }
      return switchProvider(to: nil)
    }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  /// Undoes the CLI's switch to another model, from the Model menu or the link on the CLI's notice.
  @objc func switchBackModel(_ sender: Any?) {
    guard let value = conversation.modelFallback?.value else { return }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  /// The CLI takes a custom model's server through its launch settings, so the blank conversation's process starts over on it.
  @objc func pickCustomModel(_ sender: NSMenuItem) {
    guard let picked = sender.representedObject as? CustomModelRef, picked != session?.customModel || session == nil else { return }

    switchProvider(to: picked)
  }

  @objc func pickEffort(_ sender: NSMenuItem) {
    guard let level = sender.representedObject as? String else { return }

    change(String(localized: .conversationEffortFailed)) { $0.effort = level } with: { try await $0.setEffort(level) }
  }

  /// Moves to the model's next effort level, back to the first after the last. Counts from a pick still pending, so repeated presses advance.
  @objc package func pickNextEffort(_ sender: Any?) {
    let applied = conversation.appliedPicks
    let levels = applied.model?.supportedEffortLevels ?? []
    guard session?.customModel == nil, !levels.isEmpty else { return }

    let index = conversation.pickState.displayedEffort(applied.settings.effort).flatMap { levels.firstIndex(of: $0) }
    let level = levels[index.map { ($0 + 1) % levels.count } ?? 0]
    guard let session else { return }

    conversation.pickState.changeSoon(in: session, workspace: host.workspace, remembers: true, { $0.effort = level }, apply: { try await $0.setEffort(level) }, changed: { self.showPicks(self.draftShortcode()?.shortcode) }) { error in
      self.report(error, as: String(localized: .conversationEffortFailed))
    }
  }

  /// A mode picked for a new conversation is what the next one starts in; one picked partway through, say Plan for one question, is not.
  @objc func pickPermissionMode(_ sender: NSMenuItem) {
    guard let mode = (sender.representedObject as? String).map(PermissionMode.init(rawValue:)) else { return }

    change(String(localized: .conversationModeFailed), remembers: isBlank) { $0.permissionMode = mode } with: { try await $0.setPermissionMode(mode) }
  }

  @objc package func toggleFastMode(_ sender: Any?) {
    let isOn = conversation.appliedPicks.settings.fastMode != true
    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  func change(_ failure: String, remembers: Bool = true, _ edit: @escaping (inout SessionSettings) -> Void, with apply: @escaping (LiveSession) async throws -> Void) {
    guard let session else { return }

    conversation.pickState.change(in: session, workspace: host.workspace, remembers: remembers, edit, apply: apply, changed: { self.showPicks(self.draftShortcode()?.shortcode) }) { error in
      self.report(error, as: failure)
    }
  }

  func validatePick(_ menuItem: NSMenuItem) -> Bool? {
    let pick = menuItem.representedObject as? String
    let canPick = conversation.canPick

    switch menuItem.action {
    case #selector(pickModel(_:)):
      guard session != nil, session?.customModel == nil else {
        menuItem.state = .off
        return conversation.canSwitchProvider
      }

      let models = conversation.models
      let applied = conversation.pickState.applied(to: session, among: models)
      menuItem.state = pick == applied.model.flatMap { models.shown(for: $0) }?.value ? .on : .off
      return canPick
    case #selector(switchBackModel(_:)):
      return canPick && conversation.modelFallback != nil
    case #selector(pickCustomModel(_:)):
      menuItem.state = menuItem.representedObject as? CustomModelRef == conversation.pickedCustomModel ? .on : .off
      return conversation.canSwitchProvider
    case #selector(pickEffort(_:)):
      menuItem.state = pick == conversation.appliedPicks.settings.effort ? .on : .off
      return canPick
    case #selector(pickNextEffort(_:)):
      guard let session, session.customModel == nil else { return false }

      return canPick && conversation.appliedPicks.model?.supportedEffortLevels?.isEmpty == false
    case #selector(pickNextTranscriptLevel(_:)):
      return session != nil
    case #selector(pickLens(_:)):
      guard let session, let lens = pick.flatMap(TranscriptLens.init) else { return false }

      menuItem.state = lens == self.lens ? .on : .off
      return lens == self.lens || TranscriptLens.filled(in: session.transcript).contains(lens)
    case #selector(pickPermissionMode(_:)):
      menuItem.state = pick == conversation.appliedPicks.settings.permissionMode?.rawValue ? .on : .off
      return canPick
    case #selector(toggleFastMode(_:)):
      // A model without fast mode can still turn off the flag an earlier model set.
      let applied = conversation.appliedPicks
      let pickedFast = applied.settings.fastMode == true
      menuItem.state = pickedFast ? .on : .off
      return canPick && session?.customModel == nil && (pickedFast || applied.model?.supportsFastMode == true)
    default:
      return nil
    }
  }
}
