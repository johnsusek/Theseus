import AppKit

extension NSToolbarItem.Identifier {
  static let viewerTrackingSeparator = NSToolbarItem.Identifier("viewerTrackingSeparator")
  static let viewerBack = NSToolbarItem.Identifier("viewerBack")
  static let viewerForward = NSToolbarItem.Identifier("viewerForward")
  static let viewerReload = NSToolbarItem.Identifier("viewerReload")
  static let viewerAddress = NSToolbarItem.Identifier("viewerAddress")
  static let viewerFind = NSToolbarItem.Identifier("viewerFind")
  static let viewerThumbnails = NSToolbarItem.Identifier("viewerThumbnails")
}

/// The Viewer's toolbar items in one window, the section over the Viewer in a project window or the Viewer's own window. They adapt
/// to what shows: back, forward, reload and the address for a page; the file's proxy, and Find for Markdown, for a file. The thumbnails
/// toggle sits at the right end.
@MainActor
final class ViewerToolbar: NSObject, NSTextFieldDelegate, NSSearchFieldDelegate {
  enum Content {
    /// The address field alone, for an index and for an empty Viewer.
    case address
    case page(address: String, canGoBack: Bool, canGoForward: Bool, isLoading: Bool)
    case file(URL, isMarkdown: Bool)
  }

  static let identifiers: [NSToolbarItem.Identifier] = [.viewerBack, .viewerForward, .viewerReload, .viewerAddress, .viewerFind, .viewerThumbnails]

  /// The Viewer's view the window holds, which the items act on.
  weak var controller: ViewerViewController?
  var content = Content.address { didSet { apply() } }
  /// The Viewer is on screen in the window. Every item hides while it is not.
  var isShown = false { didSet { apply() } }
  private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
  private let address = NSTextField()
  private let proxy = FileProxyView()

  var findText: String { (items[.viewerFind] as? NSSearchToolbarItem)?.searchField.stringValue ?? "" }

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
    address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    address.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
  }

  /// A new item for `identifier`, or nil for one that is not the Viewer's. Only an item for the toolbar, not for its customization
  /// palette, shows the Viewer.
  func item(_ identifier: NSToolbarItem.Identifier, forToolbar: Bool) -> NSToolbarItem? {
    let buttons: [NSToolbarItem.Identifier: (String, String, Selector)] = [
      .viewerBack: (String(localized: .menuViewerBack), "chevron.left", #selector(Viewer.viewerBack(_:))),
      .viewerForward: (String(localized: .menuViewerForward), "chevron.right", #selector(Viewer.viewerForward(_:))),
      .viewerReload: (String(localized: .menuViewerReloadPage), "arrow.clockwise", #selector(Viewer.reloadViewerPage(_:))),
      .viewerThumbnails: (String(localized: .toolbarViewerThumbnails), "rectangle.grid.3x1", #selector(Viewer.toggleViewerThumbnails(_:)))
    ]
    let item: NSToolbarItem

    if let (title, symbol, action) = buttons[identifier] {
      item = NSToolbarItem(itemIdentifier: identifier)
      item.label = title
      item.toolTip = title
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
      item.action = action
      item.autovalidates = false
    } else if identifier == .viewerAddress {
      item = NSToolbarItem(itemIdentifier: identifier)
      item.view = forToolbar ? address : NSTextField(labelWithString: String(localized: .viewerAddress))
      item.label = String(localized: .viewerAddress)
      item.isBordered = false
    } else if identifier == .viewerFind {
      let search = NSSearchToolbarItem(itemIdentifier: identifier)

      search.label = String(localized: .viewerFind)
      search.searchField.placeholderString = String(localized: .viewerFind)
      search.searchField.sendsWholeSearchString = true
      search.searchField.delegate = self
      search.searchField.target = self
      search.searchField.action = #selector(findNext(_:))
      item = search
    } else {
      return nil
    }

    return forToolbar ? adopt(item) : item
  }

  /// Takes `item` among the ones that show the Viewer and hide with it.
  func adopt(_ item: NSToolbarItem) -> NSToolbarItem {
    items[item.itemIdentifier] = item
    apply()
    return item
  }

  /// Shows what the selection can do. An address being typed is left alone, and one that was typed and left goes back to the page's.
  private func apply() {
    var isPage = false
    var isMarkdown = false
    var isFile = false

    switch content {
    case .address:
      if address.currentEditor() == nil { address.stringValue = "" }
    case .page(let shown, let canGoBack, let canGoForward, let isLoading):
      isPage = true
      items[.viewerBack]?.isEnabled = canGoBack
      items[.viewerForward]?.isEnabled = canGoForward

      if let reload = items[.viewerReload] {
        let label = String(localized: isLoading ? .menuViewerStopLoading : .menuViewerReloadPage)

        reload.image = NSImage(systemSymbolName: isLoading ? "xmark" : "arrow.clockwise", accessibilityDescription: label)
        reload.toolTip = label
      }

      if address.currentEditor() == nil { address.stringValue = shown }

      address.toolTip = shown
    case .file(let url, let markdown):
      isFile = true
      isMarkdown = markdown
      proxy.url = url
    }

    if address.currentEditor() == nil { items[.viewerAddress]?.view = isFile ? proxy : address }

    for (identifier, item) in items {
      switch identifier {
      case .viewerBack, .viewerForward, .viewerReload: item.isHidden = !isShown || !isPage
      case .viewerFind: item.isHidden = !isShown || !isMarkdown
      default: item.isHidden = !isShown
      }
    }

    hideSpaces()
  }

  /// Spaces in the section over the Viewer hide with it, or they would take a share of the width the rest of the toolbar gets.
  func hideSpaces() {
    guard let toolbar = items[.viewerTrackingSeparator]?.toolbar else { return }

    let all = toolbar.items
    guard let start = all.firstIndex(where: { $0.itemIdentifier == .viewerTrackingSeparator }) else { return }

    let end = all[start...].firstIndex { $0.itemIdentifier == .inspectorTrackingSeparator } ?? all.endIndex

    for item in all[start..<end] where item.itemIdentifier == .flexibleSpace || item.itemIdentifier == .space {
      item.isHidden = !isShown
    }
  }

  /// Puts the keyboard in the address field, which joins the window once a hidden section shows.
  func focusAddress() {
    if items[.viewerAddress]?.view === proxy { address.stringValue = "" }

    items[.viewerAddress]?.view = address
    items[.viewerAddress]?.isHidden = false
    Task { address.window?.makeFirstResponder(address) }
  }

  /// False when the file showing has no Find.
  func focusFind() -> Bool {
    guard let search = items[.viewerFind] as? NSSearchToolbarItem, !search.isHidden else { return false }

    search.beginSearchInteraction()
    return true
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
