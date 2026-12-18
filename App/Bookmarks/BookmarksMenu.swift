import AppKit
import TheseusCore

/// Fills the Bookmarks menu below its commands when it opens: a section per project with bookmarks, the front window's project first.
@MainActor
final class BookmarksMenuDelegate: NSObject, NSMenuDelegate {
  /// Add Bookmark, Pin, Edit Bookmarks and the separator below them, which stay as built.
  static let commandCount = 4
  weak var app: AppDelegate?

  func menuNeedsUpdate(_ menu: NSMenu) {
    // AppKit also updates the menu while it looks for a shortcut, which only the commands have, so a key press skips the resolving.
    guard NSApp.currentEvent?.type != .keyDown, let app else { return }

    let commands = Array(menu.items.prefix(Self.commandCount))
    let located = app.linkStore.locatedBookmarks()
    let paths = Dictionary(located.map { ($0.link.id, $0.path) }) { first, _ in first }
    let front = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first { !$0.isQuick }?.project.path
    let sections = bookmarkSections(located.map(\.link), front: front)

    commands.last?.isHidden = sections.isEmpty
    menu.items = commands + sections.flatMap { section in
      [.sectionHeader(title: URL(filePath: section.project).lastPathComponent)] + section.links.map { link in
        let item = Self.item(link, path: paths[link.id] ?? nil, app: app)
        item.action = #selector(openBookmark(_:))
        item.target = self
        return item
      }
    }
  }

  /// A bookmark's title, icon and tooltip, as the menu and Settings show it: a missing thing has a warning icon.
  static func item(_ link: ItemLink, path: String?, app: AppDelegate) -> NSMenuItem {
    let session = link.kind == .conversation ? app.workspace.session(link.key) : nil
    let isMissing = app.isMissing(link, path: path)
    let title = switch link.kind {
    case .conversation: session?.rowTitle ?? link.title
    case .file, .trigger: path.map { URL(filePath: $0).lastPathComponent } ?? link.title
    default: link.title
    }
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.representedObject = BookmarkChoice(link: link, path: path)
    item.toolTip = path ?? link.key
    item.image = isMissing ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) : image(link, path: path)
    item.image?.size = NSSize(width: 16, height: 16)

    // macOS 27 hides menu item images unless asked to show them.
    if #available(macOS 27, *) { item.preferredImageVisibility = .visible }

    return item
  }

  private static func image(_ link: ItemLink, path: String?) -> NSImage? {
    if link.kind == .file, let path { return NSWorkspace.shared.icon(forFile: path).copy() as? NSImage }

    let symbol = switch link.kind {
    case .conversation: SidebarKind.sessions.symbol
    case .artifact: SidebarKind.artifacts.symbol
    case .trigger: SidebarKind.triggers.symbol
    case .page: "globe"
    default: SidebarKind.run.symbol
    }

    return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
  }

  @objc private func openBookmark(_ sender: NSMenuItem) {
    guard let choice = sender.representedObject as? BookmarkChoice else { return }

    app?.open(choice.link, path: choice.path)
  }
}

/// A Bookmarks menu item's bookmark, and where its thing was found when the menu opened.
private struct BookmarkChoice {
  let link: ItemLink
  let path: String?
}

extension AppDelegate {
  @objc func editBookmarks(_ sender: Any?) { settings.show(.bookmarks) }
}
