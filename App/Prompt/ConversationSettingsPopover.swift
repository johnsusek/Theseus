import AppKit
import ClaudeEngine
import SwiftUI

/// A conversation's settings popover: what it shows of the session, where its picks go, and the command that opens it.
extension ConversationController: NSPopoverDelegate {
  /// The popover's picks take the same paths as the Session menu's.
  func wireSettings() {
    settings.onModel = { [unowned self] in pick(model: $0) }
    settings.onEffort = { [unowned self] in pick(effort: $0) }
    settings.onMode = { [unowned self] in pick(mode: PermissionMode(rawValue: $0)) }
    settings.onFast = { [unowned self] in setFastMode($0) }
    settings.onFavorite = { [unowned self] in pickFavorite(at: $0) }
    settings.onSaveFavorite = { [unowned self] in saveFavorite(nil) }
    settings.onEditFavorites = { [unowned self] in
      // The editor is a sheet on the conversation's window, which the popover would sit over.
      settingsPopover?.close()
      editFavorites(nil)
    }
  }

  /// Pushes the session's picks into the popover's model. A current model goes by its family's name, and Bypass Permissions by its first word, to fit a segment.
  func showSettings() {
    let models = models
    let model = pickedModel
    let levels = model?.supportedEffortLevels ?? []
    var state = ConversationSettings.State()

    state.favorites = favoriteChoices()
    state.models = models.current.map { ConversationSettings.Choice(id: $0.value, title: $0.familyName) }
    state.otherModels = models.older.map { ConversationSettings.Choice(id: $0.value, title: $0.displayName) }
    state.efforts = levels.map { ConversationSettings.Choice(id: $0, title: effortName($0)) }
    state.modes = modes.map { ConversationSettings.Choice(id: $0.rawValue, title: $0 == .bypassPermissions ? String(localized: .modeBypass) : modeName($0)) }
    state.picks = ConversationSettings.Picks(model: shownModel?.value, effort: levels.isEmpty ? nil : pickedEffort, mode: pickedMode?.rawValue, isFast: pickedFast)
    state.canPick = canPick
    // A model without fast mode can still turn off the flag an earlier model set.
    state.canPickFast = pickedFast || model?.supportsFastMode == true
    state.canSaveFavorite = canSaveFavorite

    if settings.state != state { settings.state = state }
  }

  /// Session > Show Conversation Settings and a click on the prompt's ring: the popover over the ring. The menu command closes an
  /// open one. A click on the ring closes it too, as any click outside a transient popover does, and that click goes no further,
  /// so it does not open the popover again.
  @objc func toggleConversationSettings(_ sender: Any?) {
    if let settingsPopover { return settingsPopover.close() }

    let ring = content.prompt.ring
    let hosting = NSHostingController(rootView: ConversationSettingsView(settings: settings, general: .shared))
    let popover = NSPopover()
    hosting.sizingOptions = .preferredContentSize
    popover.behavior = .transient
    popover.contentViewController = hosting
    popover.delegate = self
    settingsPopover = popover
    popover.show(relativeTo: ring.bounds, of: ring, preferredEdge: ring.isFlipped ? .minY : .maxY)
  }

  func popoverDidClose(_ notification: Notification) { settingsPopover = nil }
}
