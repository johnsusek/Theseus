import AppKit
import ClaudeWorkspace
import TheseusCore

/// A conversation's context menu items, which a project window's sidebar and history bar and the Projects window's table share, and
/// the titles of the commands that read differently by what they act on. Each window carries the commands out on its own conversations.
@MainActor
enum SessionItems {
  private static let open: (LocalizedStringResource, Selector) = (.menuConversationOpenInNewWindow, #selector(SessionCommands.openInNewWindow(_:)))

  private static let commands: [(LocalizedStringResource, Selector)] = [
    (.menuConversationMarkAsRead, #selector(SessionCommands.markSessionsRead(_:))),
    (.menuConversationPin, #selector(SessionCommands.togglePinned(_:))),
    (.bookmarkAdd, #selector(SessionCommands.toggleBookmark(_:))),
    (.menuConversationRename, #selector(SessionCommands.renameSession(_:))),
    (.menuConversationArchive, #selector(SessionCommands.toggleArchived(_:)))
  ]

  /// Open in New Window, then `extra` in a group of its own when there is any, then Mark as Read, Pin, Add Bookmark, Rename and Archive,
  /// each sending its action with `sessions` to `target`.
  static func items(_ sessions: [Session], target: AnyObject, extra: [(LocalizedStringResource, Selector)] = []) -> [NSMenuItem] {
    let item = { (entry: (LocalizedStringResource, Selector)) in
      let item = NSMenuItem(title: String(localized: entry.0), action: entry.1, keyEquivalent: "")
      item.target = target
      item.representedObject = sessions
      item.showMenuBarShortcut()
      return item
    }
    let middle = extra.isEmpty ? [] : [NSMenuItem.separator()] + extra.map(item)

    return [item(open)] + middle + [.separator()] + commands.map(item)
  }

  /// Titles `item` for `sessions` when its command is Open in New Window or Windows, Pin or Unpin, Add or Remove Bookmark, or Archive
  /// or Unarchive; leaves any other item as it is.
  static func retitle(_ item: NSMenuItem, for sessions: [Session], bookmarks: BookmarkStore) {
    let all = { (flag: KeyPath<Session, Bool>) in !sessions.isEmpty && sessions.allSatisfy { $0[keyPath: flag] } }
    let title: LocalizedStringResource? = switch item.action {
    case #selector(SessionCommands.openInNewWindow(_:)): sessions.count > 1 ? .menuConversationOpenInNewWindows : .menuConversationOpenInNewWindow
    case #selector(SessionCommands.togglePinned(_:)): all(\.isPinned) ? .menuConversationUnpin : .menuConversationPin
    case #selector(SessionCommands.toggleBookmark(_:)): bookmarkTitle(sessions.map(ItemLink.conversation), bookmarks: bookmarks)
    case #selector(SessionCommands.toggleArchived(_:)): all(\.isArchived) ? .menuConversationUnarchive : .menuConversationArchive
    default: nil
    }

    if let title { item.title = String(localized: title) }
  }

  /// Remove Bookmark when every link is bookmarked, else Add Bookmark.
  static func bookmarkTitle(_ links: [ItemLink], bookmarks: BookmarkStore) -> LocalizedStringResource {
    !links.isEmpty && links.allSatisfy(bookmarks.isBookmarked) ? .bookmarkRemove : .bookmarkAdd
  }
}
