import AppKit

extension NSToolbarItem.Identifier {
  static let viewerTrackingSeparator = NSToolbarItem.Identifier("viewerTrackingSeparator")
  static let viewerControls = NSToolbarItem.Identifier("viewerControls")
  static let viewerBack = NSToolbarItem.Identifier("viewerBack")
  static let viewerForward = NSToolbarItem.Identifier("viewerForward")
  static let viewerReload = NSToolbarItem.Identifier("viewerReload")
  static let viewerAddress = NSToolbarItem.Identifier("viewerAddress")
  static let viewerProxy = NSToolbarItem.Identifier("viewerProxy")
  static let viewerFind = NSToolbarItem.Identifier("viewerFind")
  static let viewerThumbnails = NSToolbarItem.Identifier("viewerThumbnails")
}

/// The Viewer's controls in one window's toolbar, one group item over the Viewer in a project window or in the Viewer's own window.
/// The group holds what the selection can use: back, forward, reload and the address for a page; the file's proxy, and Find for
/// Markdown, for a file. The thumbnails toggle is a toolbar item of its own, hidden with the group.
@MainActor
final class ViewerToolbar: NSObject, NSTextFieldDelegate, NSSearchFieldDelegate {
  enum Content {
    /// The address field alone, for an index and for an empty Viewer.
    case address
    case page(address: String, canGoBack: Bool, canGoForward: Bool, isLoading: Bool)
    case file(URL, isMarkdown: Bool)
  }

  /// The Viewer's view the window holds, which the controls act on.
  weak var controller: ViewerViewController?
  var content = Content.address { didSet { apply() } }
  /// The Viewer is on screen in the window. The group hides while it is not.
  var isShown = false { didSet { apply() } }
  /// The project window's separator that starts the group over the Viewer, hidden with it.
  var separator: NSToolbarItem? { didSet { apply() } }
  private var group: NSToolbarItemGroup?
  private let address = NSTextField()
  private let proxy = FileProxyView()
  private let search = NSSearchField()
  private lazy var back = Self.button(.viewerBack)
  private lazy var forward = Self.button(.viewerForward)
  private lazy var reload = Self.button(.viewerReload)
  private lazy var thumbnails = Self.button(.viewerThumbnails)
  private lazy var addressItem = Self.viewItem(.viewerAddress, address, label: String(localized: .viewerAddress))
  private lazy var proxyItem = Self.viewItem(.viewerProxy, proxy, label: String(localized: .viewerAddress))
  private lazy var findItem = Self.viewItem(.viewerFind, search, label: String(localized: .viewerFind))

  var findText: String { search.stringValue }

  override init() {
    super.init()
    address.isBezeled = true
    address.bezelStyle = .roundedBezel
    address.lineBreakMode = .byTruncatingMiddle
    address.usesSingleLineMode = true
    address.cell?.sendsActionOnEndEditing = false
    address.placeholderString = String(localized: .viewerAddress)
    address.setAccessibilityLabel(String(localized: .viewerAddress))
    address.target = self
    address.action = #selector(openAddress(_:))
    address.delegate = self
    address.setContentHuggingPriority(.defaultLow, for: .horizontal)
    address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    address.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
    search.placeholderString = String(localized: .viewerFind)
    search.sendsWholeSearchString = true
    search.delegate = self
    search.target = self
    search.action = #selector(findNext(_:))
    search.widthAnchor.constraint(equalToConstant: 180).isActive = true
  }

  /// A new item for `identifier`, or nil for one that is not the Viewer's. Only items for the toolbar, not for its customization
  /// palette, hold the Viewer's controls.
  func item(_ identifier: NSToolbarItem.Identifier, forToolbar: Bool) -> NSToolbarItem? {
    if identifier == .viewerThumbnails {
      guard forToolbar else { return Self.button(.viewerThumbnails) }

      apply()
      return thumbnails
    }

    guard identifier == .viewerControls else { return nil }

    let group = NSToolbarItemGroup(itemIdentifier: identifier)
    group.label = String(localized: .toolbarViewer)

    guard forToolbar else {
      group.subitems = [Self.button(.viewerBack), Self.button(.viewerForward), Self.button(.viewerReload)]
      return group
    }

    self.group = group
    apply()
    // The spaces after the group join the toolbar after it, so they hide on the next turn.
    Task { apply() }
    return group
  }

  private static func button(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem {
    let (title, symbol, action): (String, String, Selector) = switch identifier {
    case .viewerBack: (String(localized: .menuViewerBack), "chevron.left", #selector(Viewer.viewerBack(_:)))
    case .viewerForward: (String(localized: .menuViewerForward), "chevron.right", #selector(Viewer.viewerForward(_:)))
    case .viewerReload: (String(localized: .menuViewerReloadPage), "arrow.clockwise", #selector(Viewer.reloadViewerPage(_:)))
    default: (String(localized: .toolbarViewerThumbnails), "rectangle.grid.3x1", #selector(Viewer.toggleViewerThumbnails(_:)))
    }
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = title
    item.toolTip = title
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    item.action = action
    item.autovalidates = false
    return item
  }

  private static func viewItem(_ identifier: NSToolbarItem.Identifier, _ view: NSView, label: String) -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = label
    item.view = view
    item.isBordered = false
    return item
  }

  /// Shows what the selection can do. An address being typed is left alone, and one that was typed and left goes back to the page's.
  private func apply() {
    let editing = address.currentEditor() != nil
    var shown: [NSToolbarItem]

    switch content {
    case .address:
      if !editing { address.stringValue = "" }

      shown = [addressItem]
    case .page(let page, let canGoBack, let canGoForward, let isLoading):
      let label = String(localized: isLoading ? .menuViewerStopLoading : .menuViewerReloadPage)

      back.isEnabled = canGoBack
      forward.isEnabled = canGoForward
      reload.image = NSImage(systemSymbolName: isLoading ? "xmark" : "arrow.clockwise", accessibilityDescription: label)
      reload.toolTip = label

      if !editing { address.stringValue = page }

      address.toolTip = page
      shown = [back, forward, reload, addressItem]
    case .file(let url, let isMarkdown):
      proxy.url = url
      shown = [editing ? addressItem : proxyItem]

      if isMarkdown { shown.append(findItem) }
    }

    separator?.isHidden = !isShown
    thumbnails.isHidden = !isShown
    guard let group else { return }

    group.isHidden = !isShown

    // A space left after the hidden group splits the width with the content's own flexible space and centers its items.
    if let items = group.toolbar?.items, let start = items.firstIndex(of: group) {
      for item in items[(start + 1)...].prefix(while: { $0.itemIdentifier == .flexibleSpace || $0.itemIdentifier == .space }) { item.isHidden = !isShown }
    }

    if group.subitems.map(\.itemIdentifier) != shown.map(\.itemIdentifier) { group.subitems = shown }
  }

  /// Puts the keyboard in the address field, which joins the window once a hidden group shows.
  func focusAddress() {
    guard let group else { return }

    if group.subitems.contains(proxyItem) {
      address.stringValue = ""
      group.subitems = group.subitems.map { $0 === proxyItem ? addressItem : $0 }
    }

    group.isHidden = false
    Task { address.window?.makeFirstResponder(address) }
  }

  /// False when the file showing has no Find.
  func focusFind() -> Bool {
    guard let group, !group.isHidden, group.subitems.contains(findItem) else { return false }

    return search.window?.makeFirstResponder(search) == true
  }

  @objc private func openAddress(_ sender: Any?) {
    guard !address.stringValue.allSatisfy(\.isWhitespace) else { return }

    let text = address.stringValue

    // The field takes the page's address once it is no longer being edited.
    address.window?.makeFirstResponder(nil)
    controller?.viewer?.openTyped(text)
    controller?.focusContent()
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard notification.object as? NSTextField === address else { return }

    Task { apply() }
  }

  @objc private func findNext(_ sender: NSSearchField) { controller?.find(sender.stringValue, backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true) }

  /// Esc puts the page's address back, or leaves Find, and returns to what is showing.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }

    control.abortEditing()
    apply()
    controller?.focusContent()
    return true
  }
}
