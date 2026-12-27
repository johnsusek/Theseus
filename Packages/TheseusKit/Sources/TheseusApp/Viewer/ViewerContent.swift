import AppKit
import TheseusCore
import TheseusUI
import WebKit

/// The Viewer's area under its tabs: the selected page or file, or the start page. A page's view goes where its layout says: a web
/// view stays in it, hidden unless it is the one showing, so each keeps its size.
final class ViewerContent: NSView {
  enum Showing {
    case page(any ViewerTabPage)
    /// A page that has gone cold while its Viewer is off screen. It loads again when the Viewer shows.
    case cold(ViewerItem)
    case file(URL)
    case home(ViewerHomeContent, ViewerThumbnails)
  }

  let file = ViewerFileView()
  let home = ViewerHome()
  /// The selected item's context menu, for a right click on a file or a cold page.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let placeholder = ViewerPlaceholder()
  private var pages: [any ViewerTabPage] = []
  /// The view `show` left showing, until it is removed.
  private var shownView: NSView?
  /// The view a swipe slides.
  private var swiping: SwipeSlide?

  init() {
    super.init(frame: .zero)

    for view in [file, home, placeholder] as [NSView] {
      view.isHidden = true
      addSubview(view)
    }

    clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerContent is built in code") }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }

  /// A page under the toolbar goes in the view now, hidden, so it has a size; one below it goes in only when it shows.
  func add(_ page: any ViewerTabPage) {
    pages.append(page)

    if case .underToolbar = page.layout {
      page.pageView.isHidden = true
      addSubview(page.pageView, positioned: .below, relativeTo: nil)
    }

    place(page)
  }

  func remove(_ page: any ViewerTabPage) {
    pages.removeAll { $0 === page }
    page.pageView.removeFromSuperview()

    if shownView === page.pageView { shownView = nil }
  }

  private func place(_ page: any ViewerTabPage) {
    switch page.layout {
    case .underToolbar(let webView, let viewport): fit(webView, viewport: viewport)
    case .belowToolbar: page.pageView.frame = belowToolbar
    }
  }

  /// The area below the toolbar, which reaches over the top of the view unless the find bar sits between them. Pages and files fill
  /// the view and scroll under the toolbar.
  private var belowToolbar: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - safeAreaInsets.top, 0)) }

  override func layout() {
    super.layout()

    file.frame = bounds

    for view in [home, placeholder] as [NSView] { view.frame = belowToolbar }

    for page in pages { place(page) }
  }

  /// A web view fills the view and scrolls under the toolbar, or shows its emulated viewport below the toolbar, centered and scaled
  /// down when it is larger than the area.
  private func fit(_ webView: WKWebView, viewport: NSSize?) {
    let area = belowToolbar

    guard let viewport, area.width > 0, area.height > 0 else {
      webView.frame = bounds
      webView.obscuredContentInsets = NSEdgeInsets(top: safeAreaInsets.top, left: 0, bottom: 0, right: 0)
      webView.pageZoom = 1
      return
    }

    let scale = min(1, area.width / viewport.width, area.height / viewport.height)
    let size = NSSize(width: (viewport.width * scale).rounded(), height: (viewport.height * scale).rounded())

    webView.frame = NSRect(x: ((area.width - size.width) / 2).rounded(), y: area.height - size.height, width: size.width, height: size.height)
    webView.obscuredContentInsets = NSEdgeInsets()
    webView.pageZoom = scale
  }

  func show(_ showing: Showing) {
    var shown: NSView = placeholder

    switch showing {
    case .page(let page):
      shown = page.pageView
      place(page)
    case .cold(let item):
      placeholder.show(symbol: item.kind.symbolName, title: item.label, detail: displayAddress(item.address))
    case .file(let url):
      file.show(url)
      shown = file
    case .home(let content, let thumbnails):
      home.show(content, thumbnails: thumbnails)
      shown = home
    }

    for page in pages where page.pageView !== shown {
      if case .belowToolbar = page.layout { page.pageView.removeFromSuperview() }
    }

    if shown.superview !== self { addSubview(shown, positioned: .below, relativeTo: nil) }

    for view in subviews where view.isHidden != (view !== shown) { view.isHidden = view !== shown }

    shownView = shown
  }

  /// Starts a swipe of the view showing, over the start page when the swipe goes back to it.
  func beginSwipe(revealing behind: Showing?) {
    guard let shown = shownView else { return }

    swiping = SwipeSlide(shown)
    guard case .home(let content, let thumbnails) = behind else { return }

    home.show(content, thumbnails: thumbnails)
    addSubview(home, positioned: .below, relativeTo: shown)
    home.isHidden = false
  }

  /// Slides the swiped view by `amount` of the area's width, right for Back.
  func swipe(_ amount: CGFloat) { swiping?.move(by: amount * bounds.width) }

  func endSwipe() {
    guard let swiping else { return }

    swiping.end()
    self.swiping = nil

    if swiping.view !== home { home.isHidden = true }
  }
}
