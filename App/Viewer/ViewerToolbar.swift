import AppKit
import TabKit

extension NSToolbarItem.Identifier {
  static let viewerTrackingSeparator = NSToolbarItem.Identifier("viewerTrackingSeparator")
  static let viewerBack = NSToolbarItem.Identifier("viewerBack")
  static let viewerForward = NSToolbarItem.Identifier("viewerForward")
  static let viewerTabs = NSToolbarItem.Identifier("viewerTabs")
  static let viewerNewTab = NSToolbarItem.Identifier("viewerNewTab")
  static let viewerNextUnsaved = NSToolbarItem.Identifier("viewerNextUnsaved")
  static let viewerMarkdownSource = NSToolbarItem.Identifier("viewerMarkdownSource")
  static let panelPicker = NSToolbarItem.Identifier("panelPicker")
}

/// The Viewer's items in a project window's toolbar, over the Viewer: back and forward
/// for a page, its tabs and New Tab. The address is the selected tab's field.
@MainActor
final class ViewerToolbar: NSObject {
  enum Content: Equatable {
    /// The tabs alone, for a file or the start page.
    case tabs
    case page(canGoBack: Bool, canGoForward: Bool)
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
  var content = Content.tabs { didSet { if content != oldValue { apply() } } }
  /// The Viewer is on screen in the window. Its items hide while it is not.
  var isShown = false { didSet { apply() } }
  /// A tab other than the selected one has unsaved edits.
  var hasNextUnsaved = false { didSet { apply() } }
  /// Whether the Markdown file showing shows its source, or nil when no editable Markdown file shows.
  var markdownSource: Bool? { didSet { if markdownSource != oldValue { apply() } } }
  /// The Viewer sits above the conversation, so its items no longer follow the divider and the toggle shows the top half.
  var isStacked = false { didSet { apply() } }
  /// The project window's separator that starts the items over the Viewer, hidden with them.
  var separator: NSToolbarItem? { didSet { apply() } }
  /// The panel shows the Activity list, so only the picker shows.
  var showsActivity = false {
    didSet {
      picker.selectedSegment = showsActivity ? 1 : 0
      apply()
    }
  }
  /// Runs with true when the picker turns to Activity, false for the Viewer.
  var onPick: (Bool) -> Void = { _ in }
  private lazy var picker: NSSegmentedControl = {
    let titles = [String(localized: .toolbarViewer), String(localized: .toolbarActivity)]
    let images = ["square.on.square", "list.bullet.rectangle"].enumerated().map { index, symbol in NSImage(systemSymbolName: symbol, accessibilityDescription: titles[index]) ?? NSImage() }
    let control = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(pick(_:)))

    for (index, title) in titles.enumerated() { control.setToolTip(title, forSegment: index) }

    control.selectedSegment = 0
    return control
  }()
  /// The Viewer's items in the window's toolbar.
  private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
  /// Holds the strip of the Viewer the window holds.
  private let tabs = NSView()
  /// The toolbar folds items of equal priority from its trailing end, so a crowded conversation column would fold the Viewer's items
  /// first. They outrank the conversation's, the breadcrumb included, since the Viewer's minimum width always holds them.
  private static let priority = NSToolbarItem.VisibilityPriority(rawValue: NSToolbarItem.VisibilityPriority.high.rawValue + 1)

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
    case .panelPicker:
      item = NSToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .toolbarViewer)
      item.paletteLabel = item.label

      if forToolbar {
        item.view = picker
      } else {
        item.image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: item.label)
      }
    case .viewerTabs:
      guard forToolbar else { return Self.button(.viewerTabs) }

      item = NSToolbarItem(itemIdentifier: identifier)
      item.label = String(localized: .viewerTabs)
      item.view = tabs
      item.isBordered = false
    // Back and Forward are separate items, not an NSToolbarItemGroup: Customize Toolbar crashes on a group that is hidden.
    case .viewerBack, .viewerForward, .viewerNewTab, .viewerNextUnsaved, .viewerMarkdownSource:
      item = Self.button(identifier)
    default:
      return nil
    }

    guard forToolbar else { return item }

    item.visibilityPriority = Self.priority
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
    case .viewerNewTab: (String(localized: .menuViewerNewTab), "plus", #selector(Viewer.newViewerTab(_:)))
    case .viewerNextUnsaved: (String(localized: .menuViewerNextUnsaved), "pencil.circle", #selector(Viewer.showNextUnsavedViewerTab(_:)))
    case .viewerMarkdownSource: (String(localized: .menuViewerMarkdownSource), "chevron.left.forwardslash.chevron.right", #selector(Viewer.toggleMarkdownSource(_:)))
    default: (String(localized: .viewerTabs), "square.on.square", #selector(Viewer.newViewerTab(_:)))
    }
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = title
    item.paletteLabel = title
    item.toolTip = withShortcut(title, action)
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    item.autovalidates = false
    return item
  }

  @objc private func pick(_ sender: NSSegmentedControl) {
    onPick(sender.selectedSegment == 1)
  }

  /// Shows the tabs and what the selection can do, or only the picker while the Activity list shows.
  private func apply() {
    var shown: Set<NSToolbarItem.Identifier> = showsActivity ? [.panelPicker] : [.panelPicker, .viewerTabs, .viewerNewTab, .viewerNextUnsaved]

    items[.viewerNextUnsaved]?.isEnabled = hasNextUnsaved

    if let markdownSource, !showsActivity {
      shown.insert(.viewerMarkdownSource)
      items[.viewerMarkdownSource]?.style = markdownSource ? .prominent : .plain
    }

    switch content {
    case .tabs:
      break
    case .page(let canGoBack, let canGoForward):
      items[.viewerBack]?.isEnabled = canGoBack
      items[.viewerForward]?.isEnabled = canGoForward

      if !showsActivity { shown.formUnion([.viewerBack, .viewerForward]) }
    }

    separator?.isHidden = !isShown || isStacked

    for (identifier, item) in items { item.isHidden = !isShown || !shown.contains(identifier) }

    // A space left among or after the hidden items splits the width with the content's own flexible space and centers its items.
    guard let toolbarItems = items.values.first?.toolbar?.items, let start = toolbarItems.firstIndex(where: { items[$0.itemIdentifier] === $0 }) else { return }

    // The Viewer toggle sits over the Viewer while it shows, and over the conversation while it does not.
    if let toggle = toolbarItems.first(where: { $0.itemIdentifier == .viewerToggle }) {
      toggle.visibilityPriority = isShown ? Self.priority : .standard
      toggle.image = NSImage(systemSymbolName: isStacked ? "inset.filled.tophalf.rectangle" : "inset.filled.righthalf.rectangle", accessibilityDescription: toggle.label)
    }

    for item in toolbarItems[start...].prefix(while: { items[$0.itemIdentifier] === $0 || $0.itemIdentifier == .flexibleSpace || $0.itemIdentifier == .space }) where items[item.itemIdentifier] !== item {
      item.isHidden = !isShown
    }
  }
}
