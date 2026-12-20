import AppKit
import TheseusCore
import WebKit

/// Where the Viewer's content area puts a page's view.
enum ViewerPageLayout {
  /// A web view that fills the area and scrolls under the toolbar, or shows `viewport`, in page px, centered below the toolbar and
  /// scaled down when it is larger than the area. It stays in the view tree while hidden, so it keeps its size.
  case underToolbar(WKWebView, viewport: NSSize?)
  /// Starts below the toolbar and is in the view tree only while it shows, since a hidden view there would keep its focus and clicks.
  case belowToolbar
}

/// What the Viewer asks of the page a tab shows: a web page, a native artifact's tab or a mod's pane. The pages it keeps know it by
/// its `ViewerPage` identity. What depends only on the address, such as the tab's icon or whether it can be edited, is on the item's
/// kind, since a cold tab has no page.
@MainActor
protocol ViewerTabPage: ViewerPage {
  /// The view the content area shows.
  var pageView: NSView { get }
  /// The view that takes the keyboard when the page does.
  var focusView: NSView { get }
  /// What the find bar searches; nil leaves find to the page.
  var findClient: (any NSTextFinderClient)? { get }
  var layout: ViewerPageLayout { get }
  var canGoBack: Bool { get }
  var canGoForward: Bool { get }
  var isLoading: Bool { get }
  /// The page's own items, which its context menu puts before its item's.
  var menuItems: [NSMenuItem] { get }
  func goBack()
  func goForward()
  /// Loads, draws or builds the page again.
  func reload()
  func stopLoading()
  /// The page shows something worth a picture, so it takes one as it goes cold.
  var hasPicture: Bool { get }
  /// A picture of the page as shown, for its item's start page icon; nil when it has none.
  func snapshot() async -> NSImage?
  /// Lets go of what the page holds, as its tab closes or goes cold.
  func stop()
}

/// A page that is not a web view has no history, load or picture of its own.
extension ViewerTabPage {
  var findClient: (any NSTextFinderClient)? { nil }
  var canGoBack: Bool { false }
  var canGoForward: Bool { false }
  var isLoading: Bool { false }
  var menuItems: [NSMenuItem] { [] }
  var hasPicture: Bool { false }
  func goBack() {}
  func goForward() {}
  func stopLoading() {}
  func snapshot() async -> NSImage? { nil }
}
