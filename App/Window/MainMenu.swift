import AppKit
import Sparkle
import TheseusCore

/// The Conversation menu's submenus, whose items come from the conversation in front.
enum SessionMenu: Int {
  case model = 1, effort, mode, favorites
}

/// Fills the Conversation menu's Favorites, Model, Effort and Permission Mode submenus when the menu opens, and disables the ones with nothing to offer.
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
func makeMainMenu(updater: AnyObject, recentMenus: any NSMenuDelegate, historyMenus: HistoryMenuDelegate, moveMenus: any NSMenuDelegate, sessionMenus: any NSMenuDelegate, serverMenus: any NSMenuDelegate) -> NSMenu {
  let services = NSMenu(title: String(localized: .menuServices))
  let recent = NSMenu(title: String(localized: .menuOpenRecent))
  let history = NSMenu(title: String(localized: .menuHistory))
  let session = NSMenu(title: String(localized: .menuConversation))
  let servers = NSMenu(title: String(localized: .menuProjectServers))
  let window = NSMenu(title: String(localized: .menuWindow))
  let move = NSMenu(title: String(localized: .menuWindowMoveToWindow))
  let help = NSMenu(title: String(localized: .menuHelp))
  let main = NSMenu()

  recent.delegate = recentMenus
  history.delegate = historyMenus
  session.delegate = sessionMenus
  servers.delegate = serverMenus
  move.delegate = moveMenus

  main.items = [
    menu(.menuApp, [
      item(.menuAppAbout, #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
      item(.menuAppCheckForUpdates, #selector(SPUStandardUpdaterController.checkForUpdates(_:)), target: updater),
      .separator(),
      item(.menuAppSettings, #selector(AppDelegate.showSettings(_:)), ","),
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
      item(.menuFileNewScratchConversation, #selector(AppDelegate.newScratchConversation(_:)), "n", [.command, .option]),
      item(.menuFileNewWindow, #selector(ProjectWindowController.newWindow(_:)), "n", [.command, .shift]),
      item(.filesNewFile, #selector(FileSidebar.newFile(_:))),
      item(.filesNewFolder, #selector(FileSidebar.newFolder(_:))),
      .separator(),
      item(.menuFileOpenProject, #selector(AppDelegate.openProject(_:)), "o"),
      item(.menuFileAddProjectToWindow, #selector(ProjectWindowController.addProjectToWindow(_:)), "o", [.command, .option]),
      submenu(recent),
      .separator(),
      item(.menuFileSave, #selector(Viewer.saveViewerFile(_:)), "s"),
      .separator(),
      item(.changesOpen, #selector(FileSidebar.openFiles(_:))),
      item(.filesQuickLook, #selector(FileSidebar.quickLookFiles(_:))),
      item(.changesReveal, #selector(FileSidebar.revealFiles(_:))),
      item(.changesCopyPath, #selector(FileSidebar.copyFilePaths(_:)), "c", [.command, .option]),
      item(.filesRename, #selector(FileSidebar.renameFile(_:))),
      item(.filesDuplicate, #selector(FileSidebar.duplicateFiles(_:))),
      item(.filesMoveToTrash, #selector(FileSidebar.moveFilesToTrash(_:)), "\u{8}"),
      .separator(),
      item(.menuFileClose, #selector(AppDelegate.closeTabOrWindow(_:)), "w"),
      item(.menuFileCloseProject, #selector(ProjectWindowController.closeProject(_:)), "w", [.command, .shift])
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
        item(.menuFindSearchAllProjects, #selector(ProjectWindowController.searchAllProjects(_:)), "f", [.command, .shift]),
        find(.menuFindFindNext, .nextMatch, "g"),
        find(.menuFindFindPrevious, .previousMatch, "g", [.command, .shift]),
        find(.menuFindUseSelectionForFind, .setSearchString, ""),
        item(.menuFindJumpToSelection, #selector(NSResponder.centerSelectionInVisibleArea(_:)))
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
      item(.menuViewShowSidebar, #selector(NSSplitViewController.toggleSidebar(_:)), "1", [.control]),
      .separator(),
      item(.sidebarSessions, #selector(ProjectSplitController.showSidebarKind(_:)), "1", tag: SidebarKind.sessions.rawValue),
      item(.sidebarFiles, #selector(ProjectSplitController.showSidebarKind(_:)), "2", tag: SidebarKind.files.rawValue),
      item(.sidebarTriggers, #selector(ProjectSplitController.showSidebarKind(_:)), "3", tag: SidebarKind.triggers.rawValue),
      item(.sidebarSearch, #selector(ProjectSplitController.showSidebarKind(_:)), "4", tag: SidebarKind.search.rawValue),
      .separator(),
      menu(.menuViewSortBy, sidebarMenuItems(.order, nil)),
      menu(.menuViewGroupBy, sidebarMenuItems(.grouping, nil)),
      menu(.menuViewLastMessage, sidebarMenuItems(.messageAge, nil)),
      menu(.menuViewLastResponse, (0...5).map { item([0: .menuViewLastResponseNone, 1: .menuViewLastResponseOneLine][$0] ?? .menuViewLastResponseLines(count: $0), #selector(SessionListCommands.showResponseLines(_:)), tag: $0) }),
      item(.menuViewShowLastPrompt, #selector(SessionListCommands.toggleLastPrompt(_:))),
      item(.menuViewShowFilterBar, #selector(SessionListCommands.toggleFilterBar(_:))),
      item(.filesChangedOnly, #selector(ProjectSplitController.toggleChangedFiles(_:))),
      item(.menuViewShowArchivedSessions, #selector(SessionListCommands.toggleArchivedSessions(_:))),
      item(.menuViewSuggestArchiving, #selector(ProjectWindowController.suggestArchiving(_:))),
      .separator(),
      menu(.menuViewTranscript, [
        item(.menuViewTranscriptNormal, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.normal.rawValue),
        item(.menuViewTranscriptVerbose, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.verbose.rawValue),
        item(.menuViewTranscriptEverything, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.everything.rawValue)
      ]),
      menu(.menuViewFontSize, [
        item(.menuViewFontSizeIncrease, #selector(AppDelegate.increaseTranscriptFontSize(_:)), "+"),
        hidden(item(.menuViewFontSizeIncrease, #selector(AppDelegate.increaseTranscriptFontSize(_:)), "=")),
        item(.menuViewFontSizeDecrease, #selector(AppDelegate.decreaseTranscriptFontSize(_:)), "-"),
        .separator(),
        item(.menuViewFontSizeReset, #selector(AppDelegate.resetTranscriptFontSize(_:)), "0")
      ]),
      .separator(),
      item(.menuViewShowBottomPanel, #selector(ProjectWindowController.toggleBottomPanel(_:)), "`", [.control]),
      item(.menuViewShowViewer, #selector(Viewer.toggleViewer(_:)), "2", [.control]),
      .separator(),
      item(.menuViewShowToolbar, #selector(NSWindow.toggleToolbarShown(_:))),
      item(.menuViewCustomizeToolbar, #selector(NSWindow.runToolbarCustomizationPalette(_:))),
      .separator(),
      item(.menuViewEnterFullScreen, #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    ]),
    menu(.menuViewer, [
      item(.menuViewerOpenLocation, #selector(Viewer.openViewerLocation(_:)), "l"),
      item(.menuViewerNewTab, #selector(Viewer.newViewerTab(_:)), "t"),
      item(.menuViewerCloseTab, #selector(Viewer.closeViewerTab(_:)), "w", [.command, .option]),
      item(.menuViewerReopenClosedTab, #selector(Viewer.reopenClosedViewerTab(_:)), "t", [.command, .shift]),
      .separator(),
      // Shift-Command-] and Shift-Command-[, which type } and {.
      item(.menuViewerShowNextTab, #selector(Viewer.showNextViewerTab(_:)), "}"),
      item(.menuViewerShowPreviousTab, #selector(Viewer.showPreviousViewerTab(_:)), "{"),
      .separator(),
      item(.menuViewerBack, #selector(Viewer.viewerBack(_:))),
      item(.menuViewerForward, #selector(Viewer.viewerForward(_:))),
      item(.menuViewerReloadPage, #selector(Viewer.reloadViewerPage(_:)), "r"),
      .separator(),
      item(.viewerItemCopyAddress, #selector(Viewer.copyItemAddress(_:))),
      item(.viewerItemOpenInBrowser, #selector(Viewer.openItemInBrowser(_:)))
    ]),
    submenu(history),
    menu(.menuProject, [
      item(.menuProjectSwitch, #selector(ProjectWindowController.switchProject(_:)), "0", [.control]),
      item(.menuProjectShowNext, #selector(ProjectWindowController.showNextProject(_:)), "\t", [.control]),
      item(.menuProjectShowPrevious, #selector(ProjectWindowController.showPreviousProject(_:)), "\t", [.control, .shift]),
      .separator(),
      submenu(servers),
      .separator(),
      item(.menuProjectNewTerminal, #selector(ProjectWindowController.newTerminal(_:))),
      item(.terminalClose, #selector(ProjectWindowController.closeTerminal(_:))),
      .separator(),
      item(.triggerNew, #selector(ProjectWindowController.newTrigger(_:))),
      item(.menuProjectPauseAllTriggers, #selector(AppDelegate.togglePauseAllTriggers(_:)))
    ]),
    submenu(session),
    submenu(window),
    submenu(help)
  ]

  // The history's delegate lists projects and conversations below these, after a separator.
  history.items = [
    historyMenus.searchItem,
    item(.menuHistoryShowAll, #selector(ConversationController.toggleHistory(_:)), "y"),
    // goBack(_:) and goForward(_:) reach a focused web page before the window, so the shortcuts follow focus.
    item(.menuHistoryBack, #selector(ProjectWindowController.goBack(_:)), "["),
    item(.menuHistoryForward, #selector(ProjectWindowController.goForward(_:)), "]")
  ]

  session.items = [
    item(.menuConversationSwitch, #selector(ProjectWindowController.switchSession(_:)), "0", [.control, .shift]),
    item(.menuConversationNextUnread, #selector(ProjectWindowController.showNextUnread(_:)), "e"),
    item(.menuConversationFocusPrompt, #selector(ConversationController.focusPrompt(_:)), "j"),
    .separator(),
    item(.menuConversationAllow, #selector(ConversationController.allowRequest(_:)), "\r"),
    item(.menuConversationDeny, #selector(ConversationController.denyRequest(_:)), "\u{1b}"),
    item(.menuConversationStop, #selector(ConversationController.stopSession(_:)), "."),
    item(.menuConversationCompact, #selector(ConversationController.compactConversation(_:))),
    .separator(),
    item(.menuConversationOpenInNewWindow, #selector(ProjectWindowController.openInNewWindow(_:))),
    item(.menuConversationMarkAsRead, #selector(ProjectWindowController.markSessionsRead(_:))),
    item(.menuConversationPin, #selector(ProjectWindowController.togglePinned(_:)), "p"),
    item(.menuConversationRename, #selector(ProjectWindowController.renameSession(_:))),
    item(.changesReveal, #selector(ProjectWindowController.revealSessionFolder(_:))),
    item(.menuConversationMoveToFolder, #selector(ProjectWindowController.moveToFolder(_:))),
    item(.menuConversationArchive, #selector(ProjectWindowController.toggleArchived(_:)), "d"),
    .separator(),
    sessionSubmenu(.favoritesMenu, .favorites),
    sessionSubmenu(.menuConversationModel, .model),
    sessionSubmenu(.menuConversationEffort, .effort),
    item(.menuConversationFastMode, #selector(ConversationController.toggleFastMode(_:))),
    sessionSubmenu(.menuConversationPermissionMode, .mode)
  ]

  window.items = [
    item(.menuWindowMinimize, #selector(NSWindow.performMiniaturize(_:)), "m"),
    item(.menuWindowZoom, #selector(NSWindow.performZoom(_:))),
    submenu(move),
    .separator(),
    item(.menuWindowArtifacts, #selector(AppDelegate.showArtifacts(_:)), "a", [.command, .shift]),
    item(.menuWindowStats, #selector(AppDelegate.showStats(_:))),
    .separator(),
    item(.menuWindowBringAllToFront, #selector(NSApplication.arrangeInFront(_:)))
  ]

  NSApp.servicesMenu = services
  NSApp.windowsMenu = window
  NSApp.helpMenu = help
  return main
}

@MainActor
private func item(_ title: LocalizedStringResource, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
  let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: key)
  item.keyEquivalentModifierMask = modifiers
  item.tag = tag
  item.target = target
  return item
}

/// An item that answers its shortcut without showing, so Cmd-= works beside Cmd-+ without Shift.
@MainActor
private func hidden(_ item: NSMenuItem) -> NSMenuItem {
  item.isHidden = true
  item.allowsKeyEquivalentWhenHidden = true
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

extension AppDelegate {
  @objc func increaseTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.step(by: 1) }
  @objc func decreaseTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.step(by: -1) }
  @objc func resetTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.size = TranscriptSettings.defaultSize }
  @objc func showSettings(_ sender: Any?) { settings.showWindow(sender) }

  /// File > Close in a window with no Viewer, or a Viewer with no unpinned tabs to close.
  @objc func closeTabOrWindow(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }
}

extension AppDelegate: NSMenuItemValidation {
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(closeTabOrWindow(_:)) { return NSApp.keyWindow != nil }

    if menuItem.action == #selector(togglePauseAllTriggers(_:)) { menuItem.state = triggers.registry.pausedAll ? .on : .off }

    return true
  }
}
