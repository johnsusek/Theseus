import AppKit
import TheseusCore

/// Fills the Bookmarks menu below its commands when it opens: a section per project with bookmarks, the front window's project first.
@MainActor
public final class BookmarksMenuDelegate: NSObject, NSMenuDelegate {
  /// Add Bookmark, Pin, Edit Bookmarks and the separator below them, which stay as built.
  static let commandCount = 4
  private let services: AppServices

  public init(services: AppServices) { self.services = services }

  public func menuNeedsUpdate(_ menu: NSMenu) {
    // AppKit also updates the menu while it looks for a shortcut, which only the commands have, so a key press skips the resolving.
    guard NSApp.currentEvent?.type != .keyDown else { return }

    let commands = Array(menu.items.prefix(Self.commandCount))
    let located = services.bookmarkStore.locatedBookmarks()
    let paths = Dictionary(located.map { ($0.link.id, $0.path) }) { first, _ in first }
    let sections = bookmarkSections(located.map(\.link), front: ProjectWindowController.frontProject?.project.path)

    commands.last?.isHidden = sections.isEmpty
    menu.items = commands + sections.flatMap { section in
      [.sectionHeader(title: URL(filePath: section.project).lastPathComponent)] + section.links.map { link in
        let item = Self.item(link, path: paths[link.id] ?? nil, services: services)
        item.action = #selector(openBookmark(_:))
        item.target = self
        return item
      }
    }
  }

  /// A bookmark's title, icon and tooltip, as the menu and Settings show it: a missing thing has a warning icon.
  static func item(_ link: ItemLink, path: String?, services: AppServices) -> NSMenuItem {
    let session = link.kind == .conversation ? services.workspace.session(link.key) : nil
    let isMissing = services.isMissing(link, path: path)
    let title = switch link.kind {
    case .conversation: session?.rowTitle ?? link.title
    case .file, .trigger: path.map { URL(filePath: $0).lastPathComponent } ?? link.title
    default: link.title
    }
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.representedObject = BookmarkChoice(link: link, path: path)
    item.toolTip = path ?? link.key
    let icon = isMissing ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) : image(link, path: path)
    icon?.size = NSSize(width: 16, height: 16)
    item.showImage(icon)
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

    services.open(choice.link, path: choice.path)
  }
}

/// A Bookmarks menu item's bookmark, and where its thing was found when the menu opened.
private struct BookmarkChoice {
  let link: ItemLink
  let path: String?
}
