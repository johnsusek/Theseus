import AppKit
import ConversationKit

/// Undo and Redo, which NSWindow and text views answer but AppKit declares to Swift on no responder.
@MainActor @objc private protocol UndoActions {
  func undo(_ sender: Any?)
  func redo(_ sender: Any?)
}

/// The agent's menu bar, which never shows because the agent is never the active app. Its items give the panels' key equivalents: the
/// Edit menu's text commands and the Conversation menu's.
@MainActor
enum AgentMenu {
  static func make() -> NSMenu {
    let main = NSMenu()

    for menu in [NSMenu(), edit, conversation] {
      let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")

      item.submenu = menu
      main.addItem(item)
    }

    return main
  }

  private static var edit: NSMenu {
    let find = menu(.menuEditFind, [
      finder(.menuFindFind, .showFindInterface, "f"),
      finder(.menuFindFindNext, .nextMatch, "g"),
      finder(.menuFindFindPrevious, .previousMatch, "g", [.command, .shift]),
      finder(.menuFindUseSelectionForFind, .setSearchString, "e")
    ])
    let findItem = NSMenuItem(title: find.title, action: nil, keyEquivalent: "")

    findItem.submenu = find

    return menu(.menuEdit, [
      item(.menuEditUndo, #selector(UndoActions.undo(_:)), "z"),
      item(.menuEditRedo, #selector(UndoActions.redo(_:)), "z", [.command, .shift]),
      .separator(),
      item(.menuEditCut, #selector(NSText.cut(_:)), "x"),
      item(.menuEditCopy, #selector(NSText.copy(_:)), "c"),
      item(.menuEditPaste, #selector(NSText.paste(_:)), "v"),
      item(.menuEditPasteAndMatchStyle, #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
      item(.menuEditDelete, #selector(NSText.delete(_:))),
      item(.menuEditSelectAll, #selector(NSText.selectAll(_:)), "a"),
      .separator(),
      findItem
    ])
  }

  private static var conversation: NSMenu {
    menu(.menuConversation, [
      item(.Shared.conversationNew, #selector(AppletPanelController.newConversation(_:)), "n"),
      item(.Shared.menuConversationShowAllHistory, #selector(ConversationController.toggleHistory(_:)), "y"),
      .separator(),
      item(.Shared.menuConversationAllow, #selector(ConversationController.allowRequest(_:)), "\r"),
      item(.Shared.menuConversationDeny, #selector(ConversationController.denyRequest(_:)), "\u{1b}"),
      item(.menuConversationStop, #selector(ConversationController.stopSession(_:)), ".")
    ])
  }

  private static func menu(_ title: LocalizedStringResource, _ items: [NSMenuItem]) -> NSMenu {
    let menu = NSMenu(title: String(localized: title))

    menu.items = items
    return menu
  }

  private static func item(_ title: LocalizedStringResource, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: key)

    item.keyEquivalentModifierMask = modifiers
    item.tag = tag
    return item
  }

  /// The text finder reads which command to run from the item's tag.
  private static func finder(_ title: LocalizedStringResource, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
    item(title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers, tag: action.rawValue)
  }
}
