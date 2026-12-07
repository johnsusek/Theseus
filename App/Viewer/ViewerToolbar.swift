import AppKit
import TabKit

extension NSToolbarItem.Identifier {
  static let viewerTrackingSeparator = NSToolbarItem.Identifier("viewerTrackingSeparator")
  static let viewerNavigation = NSToolbarItem.Identifier("viewerNavigation")
  static let viewerBack = NSToolbarItem.Identifier("viewerBack")
  static let viewerForward = NSToolbarItem.Identifier("viewerForward")
  static let viewerTabs = NSToolbarItem.Identifier("viewerTabs")
  static let viewerEditFile = NSToolbarItem.Identifier("viewerEditFile")
  static let viewerNewTab = NSToolbarItem.Identifier("viewerNewTab")
}

/// The Viewer's items in a project window's toolbar, over the Viewer: back and forward
/// for a page, its tabs, Edit File and New Tab. The address is the selected tab's field.
@MainActor
final class ViewerToolbar: NSObject {
  enum Content {
    /// The tabs alone, for the start page and for an empty Viewer.
    case empty
    case page(canGoBack: Bool, canGoForward: Bool)
    case file(canEdit: Bool, isEditing: Bool)
  }

  /// The Viewer's view the window holds, which the controls act on. Its tab strip moves into this toolbar, and leaves it only if
  /// still here, since another window's toolbar may have taken it first.
  weak var controller: ViewerViewController? {
    didSet {
      if let strip = oldValue?.strip, strip.superview === tabs { strip.removeFromSuperview() }
      guard let strip = controller?.strip, strip.superview !== tabs else { return }

      strip.removeFromSuperview()
      strip.translatesAutoresizingMaskIntoConstraints = false
      tabs.addSubview(strip)

      NSLayoutConstraint.activate([
        strip.topAnchor.constraint(equalTo: tabs.topAnchor),
        strip.bottomAnchor.constraint(equalTo: tabs.bottomAnchor),
        strip.leadingAnchor.constraint(equalTo: tabs.leadingAnchor),
        strip.trailingAnchor.constraint(equalTo: tabs.trailingAnchor)
      ])
    }
  }
  var content = Content.empty { didSet { apply() } }
  /// The Viewer is on screen in the window. Its items hide while it is not.
  var isShown = false { didSet { apply() } }
  /// The project window's separator that starts the items over the Viewer, hidden with them.
  var separator: NSToolbarItem? { didSet { apply() } }
  /// The Viewer's items in the window's toolbar.
  private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
  /// Holds the strip of the Viewer the window holds.
  private let tabs = NSView()
  private let back = ViewerToolbar.button(.viewerBack)
  private let forward = ViewerToolbar.button(.viewerForward)

  override init() {
    super.init()
    // The strip's track sits 1pt inside its frame, so this matches the track to the toolbar's 36pt glass platters.
    tabs.heightAnchor.constraint(equalToConstant: 38).isActive = true
    // A narrow toolbar leaves the strip this wide, where its own overflow menu takes over from the toolbar's.
    tabs.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
    tabs.setContentHuggingPriority(.defaultLow, for: .horizontal)
  }

  /// A new item for `identifier`, or nil for one that is not the Viewer's. Only items for the toolbar, not for its customization
  /// palette, hold the Viewer's controls.
  func item(_ identifier: NSToolbarItem.Identifier, forToolbar: Bool) -> NSToolbarItem? {
    let item: NSToolbarItem

    switch identifier {
    case .viewerNavigation:
      let group = NSToolbarItemGroup(itemIdentifier: identifier)
      group.label = String(localized: .toolbarViewerNavigation)
      group.subitems = forToolbar ? [back, forward] : [Self.button(.viewerBack), Self.button(.viewerForward)]
      // apply() sets Back and Forward from the page; the group's own validation would enable them whenever the Viewer is reachable.
      group.autovalidates = false
      item = group
    case .viewerTabs:
      guard forToolbar else { return Self.button(.viewerTabs) }

      item = NSToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .viewerTabs)
      item.view = tabs
      item.isBordered = false
    case .viewerNewTab, .viewerEditFile:
      item = Self.button(identifier)
    default:
      return nil
    }

    guard forToolbar else { return item }

    items[identifier] = item
    apply()
    // The spaces after the Viewer's items join the toolbar after them, so they hide on the next turn.
    Task { apply() }
    return item
  }

  private static func button(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
    let (title, symbol, action): (String, String, Selector) = switch identifier {
    case .viewerBack: (String(localized: .menuViewerBack), "chevron.left", #selector(Viewer.viewerBack(_:)))
    case .viewerForward: (String(localized: .menuViewerForward), "chevron.right", #selector(Viewer.viewerForward(_:)))
    case .viewerEditFile: (String(localized: .menuViewerEditFile), "pencil", #selector(Viewer.toggleViewerFileEditing(_:)))
    case .viewerNewTab: (String(localized: .menuViewerNewTab), "plus", #selector(Viewer.newViewerTab(_:)))
    default: (String(localized: .viewerTabs), "square.on.square", #selector(Viewer.newViewerTab(_:)))
    }
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = title
    item.paletteLabel = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    item.autovalidates = false
    return item
  }

  /// Shows the tabs and what the selection can do.
  private func apply() {
    var shown: Set<NSToolbarItem.Identifier> = [.viewerTabs, .viewerNewTab]

    switch content {
    case .empty:
      break
    case .file(let canEdit, let isEditing):
      if canEdit || isEditing, let edit = items[.viewerEditFile] {
        let title = String(localized: isEditing ? .menuViewerPreviewFile : .menuViewerEditFile)

        edit.label = title
        edit.toolTip = title
        edit.image = NSImage(systemSymbolName: isEditing ? "eye" : "pencil", accessibilityDescription: title)
        shown.insert(.viewerEditFile)
      }
    case .page(let canGoBack, let canGoForward):
      back.isEnabled = canGoBack
      forward.isEnabled = canGoForward
      shown.insert(.viewerNavigation)
    }

    separator?.isHidden = !isShown

    for (identifier, item) in items { item.isHidden = !isShown || !shown.contains(identifier) }

    // A space left among or after the hidden items splits the width with the content's own flexible space and centers its items.
    guard let toolbarItems = items.values.first?.toolbar?.items, let start = toolbarItems.firstIndex(where: { items[$0.itemIdentifier] === $0 }) else { return }

    for item in toolbarItems[start...].prefix(while: { items[$0.itemIdentifier] === $0 || $0.itemIdentifier == .flexibleSpace || $0.itemIdentifier == .space }) where items[item.itemIdentifier] !== item {
      item.isHidden = !isShown
    }
  }
}
