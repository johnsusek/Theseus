import AppKit

/// The Viewer's area under its tabs: the selected page or file, or the start page. Every live page's web view stays in it, hidden
/// unless it is the one showing, so each keeps its size.
final class ViewerContent: NSView {
  enum Showing {
    case page(LivePage)
    /// A page that has gone cold while its Viewer is off screen. It loads again when the Viewer shows.
    case cold(ViewerItem)
    case file(URL)
    case home([ViewerItem], [ViewerImage], ViewerThumbnails)
  }

  let file = ViewerFileView()
  let home = ViewerHome()
  /// The selected item's context menu, for a right click on a file or a cold page.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let placeholder = ViewerPlaceholder()
  private var pages: [LivePage] = []
  /// The view a swipe slides, and its frame before the swipe.
  private var swiping: (view: NSView, frame: NSRect)?
  /// The opaque card under the swiped view, so what it reveals does not show through it.
  private let swipeCard = NSBox()

  init() {
    super.init(frame: .zero)

    for view in [file, home, placeholder] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      view.isHidden = true
      addSubview(view)
    }

    clipsToBounds = true
    swipeCard.boxType = .custom
    swipeCard.borderWidth = 0
    swipeCard.fillColor = .windowBackgroundColor
    swipeCard.wantsLayer = true
    swipeCard.shadow = NSShadow()
    swipeCard.shadow?.shadowBlurRadius = 8
    swipeCard.shadow?.shadowColor = .black.withAlphaComponent(0.25)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerContent is built in code") }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()

    menu.items = menuItems()
    return menu.items.isEmpty ? nil : menu
  }

  func add(_ page: LivePage) {
    pages.append(page)
    page.webView.isHidden = true
    addSubview(page.webView, positioned: .below, relativeTo: nil)
    fit(page)
  }

  override func layout() {
    super.layout()

    for page in pages { fit(page) }
  }

  /// A page fills the area, or shows its emulated viewport at the top, centered and scaled down when it is larger than the area.
  private func fit(_ page: LivePage) {
    guard let viewport = page.viewport, bounds.width > 0, bounds.height > 0 else {
      page.webView.frame = bounds
      page.webView.pageZoom = 1
      return
    }

    let scale = min(1, bounds.width / viewport.width, bounds.height / viewport.height)
    let size = NSSize(width: (viewport.width * scale).rounded(), height: (viewport.height * scale).rounded())

    page.webView.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: isFlipped ? 0 : bounds.height - size.height, width: size.width, height: size.height)
    page.webView.pageZoom = scale
  }

  func remove(_ page: LivePage) {
    pages.removeAll { $0 === page }
    page.webView.removeFromSuperview()
  }

  func show(_ showing: Showing) {
    var shown: NSView = placeholder

    switch showing {
    case .page(let page):
      shown = page.webView
    case .cold(let item):
      placeholder.show(symbol: "globe", title: item.label, detail: item.address)
    case .file(let url):
      file.show(url)
      shown = file
    case .home(let items, let images, let thumbnails):
      home.show(items, images: images, thumbnails: thumbnails)
      shown = home
    }

    for view in subviews where view.isHidden != (view !== shown) { view.isHidden = view !== shown }
  }

  /// Starts a swipe of the view showing, over the start page when the swipe goes back to it.
  func beginSwipe(revealing behind: Showing?) {
    guard let shown = subviews.last(where: { !$0.isHidden }) else { return }

    swiping = (shown, shown.frame)
    swipeCard.frame = bounds
    addSubview(swipeCard, positioned: .below, relativeTo: shown)
    guard case .home(let items, let images, let thumbnails) = behind else { return }

    home.show(items, images: images, thumbnails: thumbnails)
    addSubview(home, positioned: .below, relativeTo: swipeCard)
    home.isHidden = false
  }

  /// Slides the swiped view by `amount` of the area's width, right for Back.
  func swipe(_ amount: CGFloat) {
    guard let swiping else { return }

    swiping.view.frame.origin.x = swiping.frame.origin.x + amount * bounds.width
    swipeCard.frame.origin.x = amount * bounds.width
  }

  func endSwipe() {
    guard let swiping else { return }

    swiping.view.frame = swiping.frame
    swipeCard.removeFromSuperview()
    self.swiping = nil

    if swiping.view !== home { home.isHidden = true }
  }
}
