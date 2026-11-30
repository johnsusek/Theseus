import AppKit

/// The Session menu's submenus, whose items come from the conversation in front.
enum SessionMenu: Int {
  case model = 1, effort, mode, favorites
}

/// Fills the Session menu's Favorites, Model, Effort and Permission Mode submenus when the menu opens, and disables the ones with nothing to offer.
final class SessionMenuDelegate: NSObject, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    // With a popover open the key window is the popover's, and the conversation is the main window.
    // An inactive app has neither, and accessibility clients still open its menus, so the frontmost conversation answers.
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)
    let windows = front.isEmpty ? NSApp.orderedWindows : front
    let conversation = windows.lazy.compactMap { ($0.windowController as? ProjectWindowController)?.current }.first

    for item in menu.items {
      guard let submenu = item.submenu, let kind = SessionMenu(rawValue: item.tag) else { continue }

      submenu.items = conversation?.menuItems(kind) ?? []
      item.isEnabled = submenu.numberOfItems > 0
    }
  }
}

/// The menu bar. Every action goes to the responder chain, so commands follow the key window and disable when nothing takes them.
@MainActor
func makeMainMenu(projectMenus: any NSMenuDelegate, sessionMenus: any NSMenuDelegate, controlMenus: any NSMenuDelegate) -> NSMenu {
  let services = NSMenu(title: String(localized: .menuServices))
  let recent = NSMenu(title: String(localized: .menuOpenRecent))
  let projects = NSMenu(title: String(localized: .menuProjects))
  let session = NSMenu(title: String(localized: .menuSession))
  let controls = NSMenu(title: String(localized: .menuControls))
  let window = NSMenu(title: String(localized: .menuWindow))
  let help = NSMenu(title: String(localized: .menuHelp))
  let main = NSMenu()

  recent.delegate = projectMenus
  projects.delegate = projectMenus
  session.delegate = sessionMenus
  controls.delegate = controlMenus

  main.items = [
    menu(.menuApp, [
      item(.menuAppAbout, #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
      .separator(),
      submenu(services),
      .separator(),
      item(.menuAppHide, #selector(NSApplication.hide(_:)), "h"),
      item(.menuAppHideOthers, #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item(.menuAppShowAll, #selector(NSApplication.unhideAllApplications(_:))),
      .separator(),
      item(.menuAppQuit, #selector(NSApplication.terminate(_:)), "q")
    ]),
    menu(.menuFile, [
      item(.menuFileNewConversation, #selector(AppDelegate.newConversation(_:)), "n"),
      item(.menuFileNewWindow, #selector(ProjectWindowController.newWindow(_:)), "n", [.command, .shift]),
      item(.menuFileOpenProject, #selector(AppDelegate.openProject(_:)), "o"),
      submenu(recent),
      .separator(),
      item(.menuFileClose, #selector(NSWindow.performClose(_:)), "w")
    ]),
    menu(.menuEdit, [
      item(.menuEditUndo, Selector(("undo:")), "z"),
      item(.menuEditRedo, Selector(("redo:")), "z", [.command, .shift]),
      .separator(),
      item(.menuEditCut, #selector(NSText.cut(_:)), "x"),
      item(.menuEditCopy, #selector(NSText.copy(_:)), "c"),
      item(.menuEditPaste, #selector(NSText.paste(_:)), "v"),
      item(.menuEditPasteAndMatchStyle, #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
      item(.menuEditDelete, #selector(NSText.delete(_:))),
      item(.menuEditSelectAll, #selector(NSText.selectAll(_:)), "a"),
      .separator(),
      menu(.menuEditFind, [
        find(.menuFindFind, .showFindInterface, "f"),
        find(.menuFindFindAndReplace, .showReplaceInterface, "f", [.command, .option]),
        find(.menuFindFindNext, .nextMatch, "g"),
        find(.menuFindFindPrevious, .previousMatch, "g", [.command, .shift]),
        find(.menuFindUseSelectionForFind, .setSearchString, "e"),
        item(.menuFindJumpToSelection, #selector(NSResponder.centerSelectionInVisibleArea(_:)), "j")
      ]),
      menu(.menuEditSpellingAndGrammar, [
        item(.menuSpellingShowSpellingAndGrammar, #selector(NSText.showGuessPanel(_:)), ":"),
        item(.menuSpellingCheckDocumentNow, #selector(NSText.checkSpelling(_:)), ";"),
        .separator(),
        item(.menuSpellingCheckSpellingWhileTyping, #selector(NSTextView.toggleContinuousSpellChecking(_:))),
        item(.menuSpellingCheckGrammarWithSpelling, #selector(NSTextView.toggleGrammarChecking(_:))),
        item(.menuSpellingCorrectSpellingAutomatically, #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)))
      ]),
      menu(.menuEditSubstitutions, [
        item(.menuSubstitutionsShowSubstitutions, #selector(NSTextView.orderFrontSubstitutionsPanel(_:))),
        .separator(),
        item(.menuSubstitutionsSmartCopyPaste, #selector(NSTextView.toggleSmartInsertDelete(_:))),
        item(.menuSubstitutionsSmartQuotes, #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:))),
        item(.menuSubstitutionsSmartDashes, #selector(NSTextView.toggleAutomaticDashSubstitution(_:))),
        item(.menuSubstitutionsSmartLinks, #selector(NSTextView.toggleAutomaticLinkDetection(_:))),
        item(.menuSubstitutionsDataDetectors, #selector(NSTextView.toggleAutomaticDataDetection(_:))),
        item(.menuSubstitutionsTextReplacement, #selector(NSTextView.toggleAutomaticTextReplacement(_:)))
      ]),
      menu(.menuEditTransformations, [
        item(.menuTransformationsMakeUpperCase, #selector(NSResponder.uppercaseWord(_:))),
        item(.menuTransformationsMakeLowerCase, #selector(NSResponder.lowercaseWord(_:))),
        item(.menuTransformationsCapitalize, #selector(NSResponder.capitalizeWord(_:)))
      ]),
      menu(.menuEditSpeech, [
        item(.menuSpeechStartSpeaking, #selector(NSTextView.startSpeaking(_:))),
        item(.menuSpeechStopSpeaking, #selector(NSTextView.stopSpeaking(_:)))
      ])
    ]),
    menu(.menuView, [
      item(.menuViewShowSidebar, #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
      menu(.menuViewSortBy, sidebarMenuItems(.order)),
      menu(.menuViewGroupBy, sidebarMenuItems(.grouping)),
      menu(.menuViewLastMessage, sidebarMenuItems(.messageAge)),
      menu(.menuViewLastResponse, (0...5).map { item([0: .menuViewLastResponseNone, 1: .menuViewLastResponseOneLine][$0] ?? .menuViewLastResponseLines(count: $0), #selector(ProjectWindowController.showResponseLines(_:)), tag: $0) }),
      item(.menuViewShowLastPrompt, #selector(ProjectWindowController.toggleLastPrompt(_:))),
      .separator(),
      item(.menuViewShowAgents, #selector(ConversationController.showAgents(_:)), "a", [.command, .control]),
      item(.menuViewShowChanges, #selector(ConversationController.showChanges(_:)), "c", [.command, .control]),
      item(.menuViewShowVerboseTranscript, #selector(ConversationController.toggleVerboseTranscript(_:))),
      item(.menuViewShowHistory, #selector(ConversationController.toggleHistory(_:)), "y"),
      .separator(),
      item(.menuViewShowBrowser, #selector(Browser.toggleBrowser(_:)), "b", [.command, .option]),
      item(.menuViewDetachBrowser, #selector(Browser.toggleBrowserDetached(_:))),
      item(.menuViewShowPreview, #selector(Preview.togglePreview(_:))),
      item(.menuViewDetachPreview, #selector(Preview.togglePreviewDetached(_:))),
      item(.menuViewShowPrivateDesktop, #selector(DesktopPane.togglePrivateDesktop(_:))),
      item(.menuViewDetachPrivateDesktop, #selector(DesktopPane.togglePrivateDesktopDetached(_:))),
      item(.menuViewEnterPictureInPicture, #selector(DesktopPane.togglePictureInPicture(_:))),
      .separator(),
      item(.menuViewShowToolbar, #selector(NSWindow.toggleToolbarShown(_:))),
      item(.menuViewCustomizeToolbar, #selector(NSWindow.runToolbarCustomizationPalette(_:))),
      menu(.menuViewToolbarStyle, ToolbarOption.allCases.map { item($0.title, #selector(AppDelegate.toggleToolbarOption(_:)), tag: $0.rawValue) }),
      .separator(),
      item(.menuViewShowArchivedSessions, #selector(ProjectWindowController.toggleArchivedSessions(_:))),
      .separator(),
      item(.menuViewEnterFullScreen, #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    ]),
    menu(.menuBrowser, [
      item(.menuBrowserOpenLocation, #selector(Browser.openBrowserLocation(_:)), "l"),
      item(.menuBrowserNewTab, #selector(Browser.newBrowserTab(_:)), "t", [.command, .option]),
      item(.menuBrowserCloseTab, #selector(Browser.closeBrowserTab(_:)), "w", [.command, .option]),
      .separator(),
      item(.menuBrowserBack, #selector(Browser.browserBack(_:)), "["),
      item(.menuBrowserForward, #selector(Browser.browserForward(_:)), "]"),
      item(.menuBrowserReloadPage, #selector(Browser.reloadBrowserPage(_:)), "r")
    ]),
    submenu(controls),
    submenu(projects),
    submenu(session),
    submenu(window),
    submenu(help)
  ]

  session.items = [
    item(.menuSessionAllow, #selector(ConversationController.allowRequest(_:)), "\r"),
    item(.menuSessionDeny, #selector(ConversationController.denyRequest(_:)), "d"),
    .separator(),
    item(.menuSessionOpenInNewWindow, #selector(ProjectWindowController.openInNewWindow(_:))),
    item(.menuSessionMarkAsRead, #selector(ProjectWindowController.markSessionsRead(_:))),
    item(.menuSessionPin, #selector(ProjectWindowController.togglePinned(_:))),
    item(.menuSessionRename, #selector(ProjectWindowController.renameSession(_:))),
    item(.menuSessionArchive, #selector(ProjectWindowController.toggleArchived(_:))),
    .separator(),
    item(.menuSessionStop, #selector(ConversationController.stopSession(_:)), "."),
    .separator(),
    sessionSubmenu(.favoritesMenu, .favorites),
    sessionSubmenu(.menuSessionModel, .model),
    sessionSubmenu(.menuSessionEffort, .effort),
    item(.menuSessionFastMode, #selector(ConversationController.toggleFastMode(_:))),
    sessionSubmenu(.menuSessionPermissionMode, .mode)
  ]

  window.items = [
    item(.menuWindowMinimize, #selector(NSWindow.performMiniaturize(_:)), "m"),
    item(.menuWindowZoom, #selector(NSWindow.performZoom(_:))),
    .separator(),
    item(.menuWindowPrivateDesktop, #selector(AppDelegate.showPrivateDesktop(_:))),
    .separator(),
    item(.menuWindowBringAllToFront, #selector(NSApplication.arrangeInFront(_:)))
  ]

  NSApp.servicesMenu = services
  NSApp.windowsMenu = window
  NSApp.helpMenu = help
  return main
}

@MainActor
private func item(_ title: LocalizedStringResource, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
  let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: key)
  item.keyEquivalentModifierMask = modifiers
  item.tag = tag
  return item
}

/// The text finder reads which command to run from the item's tag.
@MainActor
private func find(_ title: LocalizedStringResource, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
  item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers, tag: action.rawValue)
}

@MainActor
private func submenu(_ menu: NSMenu) -> NSMenuItem {
  let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
  item.submenu = menu
  return item
}

@MainActor
private func sessionSubmenu(_ title: LocalizedStringResource, _ kind: SessionMenu) -> NSMenuItem {
  let item = submenu(NSMenu(title: String(localized: title)))
  item.tag = kind.rawValue
  return item
}

@MainActor
private func menu(_ title: LocalizedStringResource, _ items: [NSMenuItem]) -> NSMenuItem {
  let menu = NSMenu(title: String(localized: title))
  menu.items = items
  return submenu(menu)
}
