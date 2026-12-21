import AppKit
import WebKit

/// A web view whose context menu starts with the Viewer's items, above WebKit's own. Find goes to the Viewer, since WebKit's own
/// find has no bar to show.
final class ViewerWebView: WKWebView {
  var menuItems: () -> [NSMenuItem] = { [] }
  var onFind: (Any?) -> Void = { _ in }

  override func performTextFinderAction(_ sender: Any?) { onFind(sender) }

  /// WebKit leaves this out of its find client, and a finder takes a client without it as editable, so its bar offered Replace.
  override var isEditable: Bool { false }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)

    let items = menuItems()
    guard !items.isEmpty else { return }

    if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }

    for item in items.reversed() { menu.insertItem(item, at: 0) }
  }
}
