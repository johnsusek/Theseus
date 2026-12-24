import AppKit
import TheseusCore

/// Undo and Redo, which NSWindow, text views and web views answer but AppKit declares to Swift on no responder.
@MainActor @objc protocol UndoActions {
  func undo(_ sender: Any?)
  func redo(_ sender: Any?)
}

/// The Conversation menu's submenus, whose items come from the conversation in front.
enum SessionMenu: Int {
  case model = 1, effort, mode, transcript, folder
}

/// Disables the Conversation menu's Move to Folder, Model, Effort and Permission Mode submenus when they have nothing to offer.
/// AppKit runs this on every key press, so the submenus fill themselves only when they open.
public final class SessionMenuDelegate: NSObject, NSMenuDelegate {
  private let submenus = SessionSubmenuDelegate()

  public func menuNeedsUpdate(_ menu: NSMenu) {
    let conversation = ProjectWindowController.front?.current

    for item in menu.items {
      guard let submenu = item.submenu, let kind = SessionMenu(rawValue: item.tag) else { continue }

      submenu.delegate = submenus
      item.isEnabled = conversation?.hasMenuItems(kind) == true
    }
  }
}

/// Fills a Conversation submenu from the conversation in front as it opens. Its items have no shortcuts, so key presses skip it.
final class SessionSubmenuDelegate: NSObject, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let kind = kind(of: menu) else { return }

    menu.items = ProjectWindowController.front?.current?.menuItems(kind) ?? []
  }

  func menuWillOpen(_ menu: NSMenu) {
    guard kind(of: menu) == .model, let conversation = ProjectWindowController.front?.current else { return }

    conversation.services.modelServers.fetchAll()
  }

  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }

  private func kind(of menu: NSMenu) -> SessionMenu? { menu.supermenu?.items.first { $0.submenu === menu }.flatMap { SessionMenu(rawValue: $0.tag) } }
}

@MainActor
public final class ViewMenuDelegate: NSObject, NSMenuDelegate {
  static let projectsOnly = NSUserInterfaceItemIdentifier("ProjectsOnly")

  public func menuNeedsUpdate(_ menu: NSMenu) {
    let showsProjects = [NSApp.keyWindow, NSApp.mainWindow].contains { $0?.windowController is ProjectsWindowController }

    for item in menu.items + menu.items.flatMap({ $0.submenu?.items ?? [] }) where item.identifier == Self.projectsOnly { item.isHidden = !showsProjects }

    for item in menu.items where item.action == #selector(ProjectWindowController.showAppletList(_:)) {
      menu.removeItem(item)
    }

    guard let host = ProjectWindowController.front, let lists = host.split.container?.visibleAppletLists,
          let anchor = menu.items.firstIndex(where: { $0.action == #selector(ProjectSplitController.showSidebarKind(_:)) && $0.tag == SidebarKind.skills.tag }) else { return }

    for (index, list) in lists.enumerated() {
      let item = NSMenuItem(title: list.mount.title, action: #selector(ProjectWindowController.showAppletList(_:)), keyEquivalent: "")
      item.target = host
      item.representedObject = list.address
      menu.insertItem(item, at: anchor + index + 1)
    }
  }
}

/// The menu bar. Every action goes to the responder chain, so commands follow the key window and disable when nothing takes them.
/// `checkForUpdates` comes ready-made with its own target.
@MainActor
public func makeMainMenu(checkForUpdates: NSMenuItem, recentMenus: any NSMenuDelegate, appletMenus: any NSMenuDelegate, sessionMenus: any NSMenuDelegate, viewMenus: any NSMenuDelegate, serverMenus: any NSMenuDelegate, bookmarkMenus: any NSMenuDelegate) -> NSMenu {
  let services = NSMenu(title: String(localized: .menuServices))
  let recent = NSMenu(title: String(localized: .menuOpenRecent))
  let applets = NSMenu(title: String(localized: .menuFileOpenApplet))
  let session = NSMenu(title: String(localized: .menuConversation))
  let servers = NSMenu(title: String(localized: .menuProjectServers))
  let bookmarks = NSMenu(title: String(localized: .menuBookmarks))
  let window = NSMenu(title: String(localized: .menuWindow))
  let help = NSMenu(title: String(localized: .menuHelp))
  let main = NSMenu()
  let promptSuggestions = item(.menuConversationPromptSuggestions, #selector(AppActions.togglePromptSuggestions(_:)))
  promptSuggestions.toolTip = String(localized: .conversationSettingsPromptSuggestionsHelp)

  recent.delegate = recentMenus
  applets.delegate = appletMenus
  session.delegate = sessionMenus
  servers.delegate = serverMenus
  bookmarks.delegate = bookmarkMenus

  main.items = [
    menu(.menuApp, [
      item(.menuAppAbout, #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
      checkForUpdates,
      .separator(),
      item(.menuAppSettings, #selector(AppActions.showSettings(_:)), ","),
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
      item(.menuFileNewConversation, #selector(AppActions.newConversation(_:)), "n"),
      item(.menuFileNewWindow, #selector(ProjectWindowController.newWindow(_:)), "n", [.command, .option]),
      item(.menuFileQuickConversation, #selector(AppActions.showQuickConversation(_:)), "n", [.command, .shift]),
      item(.menuFileNewTheseusApplet, #selector(AppActions.newTheseusApplet(_:))),
      item(.filesNewFile, #selector(FileActions.newFile(_:))),
      item(.filesNewFolder, #selector(FileActions.newFolder(_:))),
      .separator(),
      item(.menuFileOpenProject, #selector(AppActions.openProject(_:)), "o"),
      submenu(recent),
      submenu(applets),
      item(.menuProjectAddFolder, #selector(ProjectWindowController.addFolderToProject(_:))),
      .separator(),
      item(.menuFileSave, #selector(Viewer.saveViewerFile(_:)), "s"),
      .separator(),
      item(.changesOpen, #selector(FileActions.openFiles(_:))),
      item(.filesQuickLook, #selector(FileActions.quickLookFiles(_:))),
      item(.changesReveal, #selector(FileActions.revealFiles(_:))),
      item(.changesCopyPath, #selector(FileActions.copyFilePaths(_:)), "c", [.command, .option]),
      item(.filesRename, #selector(FileActions.renameFile(_:))),
      item(.filesDuplicate, #selector(FileActions.duplicateFiles(_:))),
      item(.filesMoveToTrash, #selector(FileActions.moveFilesToTrash(_:)), "\u{8}"),
      .separator(),
      item(.appletVouchAllow, #selector(ArtifactCommands.vouchForApplet(_:))),
      item(.appletMenuShowSource, #selector(ArtifactCommands.showAppletSource(_:))),
      item(.appletMenuRemove, #selector(ArtifactCommands.removeApplet(_:))),
      .separator(),
      item(.menuFileClose, #selector(AppActions.closeTabOrWindow(_:)), "w")
    ]),
    menu(.menuEdit, [
      item(.menuEditUndo, #selector(UndoActions.undo(_:)), "z"),
      item(.menuEditRedo, #selector(UndoActions.redo(_:)), "z", [.command, .shift]),
      item(.appletMenuUndoSend, #selector(ArtifactCommands.undoSend(_:))),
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
      item(SidebarSection.sessionsTitle, #selector(ProjectSplitController.showSidebarKind(_:)), "1", tag: SidebarKind.sessions.tag),
      item(.sidebarFiles, #selector(ProjectSplitController.showSidebarKind(_:)), "2", tag: SidebarKind.files.tag),
      item(.sidebarRun, #selector(ProjectSplitController.showSidebarKind(_:)), "3", tag: SidebarKind.run.tag),
      item(.sidebarTriggers, #selector(ProjectSplitController.showSidebarKind(_:)), "4", tag: SidebarKind.triggers.tag),
      item(.sidebarArtifacts, #selector(ProjectSplitController.showSidebarKind(_:)), "5", tag: SidebarKind.artifacts.tag),
      item(.sidebarSearch, #selector(ProjectSplitController.showSidebarKind(_:)), "6", tag: SidebarKind.search.tag),
      item(.sidebarMemories, #selector(ProjectSplitController.showSidebarKind(_:)), "7", tag: SidebarKind.memories.tag),
      item(.sidebarSkills, #selector(ProjectSplitController.showSidebarKind(_:)), "8", tag: SidebarKind.skills.tag),
      .separator(),
      menu(.menuViewSortBy, choiceItems(SidebarStyle.Order.self, action: #selector(SessionListCommands.sortSidebar(_:)))),
      menu(.menuViewGroupBy, [projectsOnly(item(.projectsGroupingProject, #selector(ProjectsWindowController.groupByProject(_:))))] + choiceItems(SidebarStyle.Grouping.self, action: #selector(SessionListCommands.groupSidebar(_:)))),
      projectsOnly(item(.projectsFilter, #selector(ProjectsWindowController.toggleConversationFilter(_:)), "l", [.command, .shift])),
      projectsOnly(menu(.projectsFilterBy, SidebarStatus.allCases.map { status in
        let item = NSMenuItem(title: status.title, action: #selector(ProjectsWindowController.filterByStatus(_:)), keyEquivalent: "")
        item.tag = status.rawValue
        return item
      } + [
        .separator(),
        item(SidebarSection.pinnedTitle, #selector(ProjectsWindowController.filterPinned(_:))),
        .separator(),
        item(.projectsShowArchived, #selector(ProjectsWindowController.toggleShowArchived(_:)))
      ])),
      projectsOnly(.separator()),
      projectsOnly(item(.projectsShowPreview, #selector(ProjectsWindowController.togglePreview(_:)))),
      menu(.menuViewLastResponse, (0...5).map { item([0: .menuViewLastResponseNone, 1: .menuViewLastResponseOneLine][$0] ?? .menuViewLastResponseLines(count: $0), #selector(SessionListCommands.showResponseLines(_:)), tag: $0) }),
      item(.menuViewShowLastPrompt, #selector(SessionListCommands.toggleLastPrompt(_:))),
      item(.menuViewShowStatusLine, #selector(SessionListCommands.toggleStatusLine(_:))),
      item(.menuViewShowFilterBar, #selector(SessionListCommands.toggleFilterBar(_:))),
      item(.filesChangedOnly, #selector(ProjectSplitController.toggleChangedFiles(_:))),
      .separator(),
      menu(.menuViewTranscript, [
        item(.menuViewTranscriptNormal, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.normal.rawValue),
        item(.menuViewTranscriptVerbose, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.verbose.rawValue),
        item(.menuViewTranscriptEverything, #selector(ProjectSplitController.showTranscriptLevel(_:)), tag: TranscriptLevel.everything.rawValue)
      ]),
      menu(.menuViewFontSize, [
        item(.menuViewFontSizeIncrease, #selector(AppActions.increaseTranscriptFontSize(_:)), "+"),
        hidden(item(.menuViewFontSizeIncrease, #selector(AppActions.increaseTranscriptFontSize(_:)), "=")),
        item(.menuViewFontSizeDecrease, #selector(AppActions.decreaseTranscriptFontSize(_:)), "-"),
        .separator(),
        item(.menuViewFontSizeReset, #selector(AppActions.resetTranscriptFontSize(_:)), "0")
      ]),
      menu(.menuViewImageSize, [
        item(.menuViewFontSizeIncrease, #selector(AppActions.increaseImageSize(_:)), "+", [.command, .option]),
        hidden(item(.menuViewFontSizeIncrease, #selector(AppActions.increaseImageSize(_:)), "=", [.command, .option])),
        item(.menuViewFontSizeDecrease, #selector(AppActions.decreaseImageSize(_:)), "-", [.command, .option]),
        .separator(),
        item(.menuViewFontSizeReset, #selector(AppActions.resetImageSize(_:)), "0", [.command, .option])
      ]),
      .separator(),
      item(.menuViewShowBottomPanel, #selector(ProjectWindowController.toggleBottomPanel(_:)), "`", [.control]),
      item(.menuViewShowViewer, #selector(Viewer.toggleViewer(_:)), "2", [.control]),
      item(.menuViewShowActivity, #selector(ProjectWindowController.toggleActivity(_:)), "3", [.control]),
      .separator(),
      item(.menuViewShowJumpBar, #selector(ProjectWindowController.toggleJumpBar(_:))),
      item(.menuViewShowHistoryBar, #selector(ProjectWindowController.toggleHistoryBar(_:))),
      item(.menuViewShowToolbar, #selector(NSWindow.toggleToolbarShown(_:))),
      item(.menuViewCustomizeToolbar, #selector(NSWindow.runToolbarCustomizationPalette(_:))),
      .separator(),
      item(.menuViewEnterFullScreen, #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    ], delegate: viewMenus),
    menu(.menuViewer, [
      item(.menuViewerOpenLocation, #selector(Viewer.openViewerLocation(_:)), "l"),
      item(.menuViewerNewTab, #selector(Viewer.newViewerTab(_:)), "t"),
      item(.menuViewerCloseTab, #selector(Viewer.closeViewerTab(_:)), "w", [.command, .option]),
      item(.menuViewerReopenClosedTab, #selector(Viewer.reopenClosedViewerTab(_:)), "t", [.command, .shift]),
      .separator(),
      // Shift-Command-] and Shift-Command-[, which type } and {.
      item(.menuViewerShowNextTab, #selector(Viewer.showNextViewerTab(_:)), "}"),
      item(.menuViewerShowPreviousTab, #selector(Viewer.showPreviousViewerTab(_:)), "{"),
      item(.menuViewerNextUnsaved, #selector(Viewer.showNextUnsavedViewerTab(_:))),
      .separator(),
      item(.menuViewerBack, #selector(Viewer.viewerBack(_:))),
      item(.menuViewerForward, #selector(Viewer.viewerForward(_:))),
      item(.menuViewerReloadPage, #selector(Viewer.reloadViewerPage(_:)), "r"),
      item(.menuViewerMarkdownSource, #selector(Viewer.toggleMarkdownSource(_:)), "u", [.command, .option]),
      item(.menuViewerWrapLines, #selector(Viewer.toggleLineWrap(_:)), "l", [.command, .control, .shift]),
      .separator(),
      item(.viewerItemCopyAddress, #selector(Viewer.copyItemAddress(_:))),
      item(.viewerItemOpenInBrowser, #selector(Viewer.openItemInBrowser(_:)))
    ]),
    menu(.menuProject, [
      item(.menuProjectSwitch, #selector(ProjectWindowController.switchProject(_:)), "0", [.control]),
      .separator(),
      item(.menuProjectNewFolder, #selector(SessionCommands.newSessionFolder(_:))),
      item(.menuProjectRenameFolder, #selector(SessionCommands.renameFolder(_:))),
      item(.sidebarFolderDelete, #selector(SessionCommands.deleteFolder(_:))),
      .separator(),
      submenu(servers),
      .separator(),
      item(.appletDockMenu, #selector(ArtifactCommands.addToDock(_:))),
      .separator(),
      item(.menuProjectNewTerminal, #selector(ProjectWindowController.newTerminal(_:))),
      item(.terminalClose, #selector(ProjectWindowController.closeTerminal(_:))),
      .separator(),
      item(.triggerNew, #selector(TriggerApproval.newTrigger(_:))),
      item(.menuProjectPauseAllTriggers, #selector(AppActions.togglePauseAllTriggers(_:)))
    ]),
    submenu(session),
    submenu(bookmarks),
    submenu(window),
    submenu(help)
  ]

  // BookmarksMenuDelegate.commandCount counts these.
  bookmarks.items = [
    item(.bookmarkAdd, #selector(SessionCommands.toggleBookmark(_:)), "d", [.command, .shift]),
    item(.menuConversationPin, #selector(SessionCommands.togglePinned(_:)), "p"),
    item(.bookmarkEdit, #selector(AppActions.editBookmarks(_:))),
    .separator()
  ]

  session.items = [
    item(.menuConversationSwitch, #selector(ProjectWindowController.switchSession(_:)), "0", [.control, .shift]),
    item(.menuConversationNextNeedingAttention, #selector(SessionCommands.showNextNeedingAttention(_:)), "e"),
    item(.menuConversationFocusPrompt, #selector(ConversationController.focusPrompt(_:)), "j"),
    .separator(),
    item(.menuConversationShowAllHistory, #selector(ConversationController.toggleHistory(_:)), "y"),
    // goBack(_:) and goForward(_:) reach a focused web page before the window, so the shortcuts follow focus.
    item(.menuConversationBack, #selector(ConversationNavigator.goBack(_:)), "["),
    item(.menuConversationForward, #selector(ConversationNavigator.goForward(_:)), "]"),
    .separator(),
    item(.menuConversationAllow, #selector(ConversationController.allowRequest(_:)), "\r"),
    item(.menuConversationDeny, #selector(ConversationController.denyRequest(_:)), "\u{1b}"),
    item(.menuConversationStop, #selector(ConversationController.stopSession(_:)), "."),
    item(.menuConversationStopSubagents, #selector(SessionCommands.stopAgents(_:))),
    item(.menuConversationCompact, #selector(ConversationController.compactConversation(_:))),
    .separator(),
    item(.menuConversationOpenInNewWindow, #selector(SessionCommands.openInNewWindow(_:))),
    item(.menuConversationMarkAsRead, #selector(SessionCommands.markSessionsRead(_:))),
    item(.menuConversationRename, #selector(SessionCommands.renameSession(_:))),
    item(.menuConversationArchive, #selector(SessionCommands.toggleArchived(_:)), "d"),
    sessionSubmenu(.menuConversationMoveToFolder, .folder),
    .separator(),
    sessionSubmenu(.menuConversationModel, .model),
    sessionSubmenu(.menuConversationEffort, .effort),
    item(.menuConversationFastMode, #selector(ConversationController.toggleFastMode(_:))),
    sessionSubmenu(.menuConversationPermissionMode, .mode),
    .separator(),
    promptSuggestions
  ]

  window.items = [
    item(.menuWindowMinimize, #selector(NSWindow.performMiniaturize(_:)), "m"),
    item(.menuWindowZoom, #selector(NSWindow.performZoom(_:))),
    .separator(),
    item(.menuWindowProjects, #selector(AppActions.showProjects(_:)), "0", [.command, .shift]),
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

/// An item that answers its shortcut without showing, so Cmd-= works beside Cmd-+ without Shift.
@MainActor
private func hidden(_ item: NSMenuItem) -> NSMenuItem {
  item.isHidden = true
  item.allowsKeyEquivalentWhenHidden = true
  return item
}

/// Marks an item the View menu shows only while the Projects window is in front.
@MainActor
private func projectsOnly(_ item: NSMenuItem) -> NSMenuItem {
  item.identifier = ViewMenuDelegate.projectsOnly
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
private func menu(_ title: LocalizedStringResource, _ items: [NSMenuItem], delegate: (any NSMenuDelegate)? = nil) -> NSMenuItem {
  let menu = NSMenu(title: String(localized: title))
  menu.items = items
  menu.delegate = delegate
  return submenu(menu)
}

/// The visible menu bar item with a shortcut that sends `action`, with `tag` for items that share one.
@MainActor
func menuBarItem(sending action: Selector, tag: Int? = nil) -> NSMenuItem? {
  var menus = [NSApp.mainMenu].compactMap(\.self)

  while let menu = menus.popLast() {
    for item in menu.items {
      if let submenu = item.submenu { menus.append(submenu) }

      if item.action == action, tag == nil || item.tag == tag, !item.isHidden, !item.keyEquivalent.isEmpty { return item }
    }
  }

  return nil
}

/// `text` followed by the menu bar shortcut for `action`, for a control's tooltip; just `text` when the command has none.
@MainActor
func withShortcut(_ text: String, _ action: Selector, tag: Int? = nil) -> String {
  guard let item = menuBarItem(sending: action, tag: tag) else { return text }

  let key = item.keyEquivalent
  let modifiers = item.keyEquivalentModifierMask.union(key != key.lowercased() ? .shift : [])
  let names: [String: String] = ["\r": "\u{21A9}", "\u{1b}": "\u{238B}", "\u{8}": "\u{232B}", "\u{7f}": "\u{232B}", "\t": "\u{21E5}", " ": "Space"]
  let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")]
  let shortcut = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + (names[key] ?? key.uppercased())
  return "\(text) (\(shortcut))"
}
