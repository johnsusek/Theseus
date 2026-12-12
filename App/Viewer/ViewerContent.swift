import AppKit
import TheseusCore
import TheseusUI

/// The Viewer's area under its tabs: the selected page or file, or the start page. Every live page's web view stays in it, hidden
/// unless it is the one showing, so each keeps its size.
final class ViewerContent: NSView {
  enum Showing {
    case page(LivePage)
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
  private var pages: [LivePage] = []
  /// The view a swipe slides, and its layer's background before the swipe.
  private var swiping: (view: NSView, background: CGColor?)?

  init() {
    super.init(frame: .zero)

    for view in [file, home, placeholder] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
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
    case .home(let content, let thumbnails):
      home.show(content, thumbnails: thumbnails)
      shown = home
    }

    for view in subviews where view.isHidden != (view !== shown) { view.isHidden = view !== shown }
  }

  /// Starts a swipe of the view showing, over the start page when the swipe goes back to it. The view gets an opaque background and
  /// a shadow for the swipe, since Markdown and images draw none and what it reveals would show through.
  func beginSwipe(revealing behind: Showing?) {
    guard let shown = subviews.last(where: { !$0.isHidden }) else { return }

    shown.wantsLayer = true
    guard let layer = shown.layer else { return }

    swiping = (shown, layer.backgroundColor)
    effectiveAppearance.performAsCurrentDrawingAppearance { layer.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    layer.shadowColor = .black
    layer.shadowOpacity = 0.25
    layer.shadowRadius = 4
    layer.shadowOffset = .zero
    layer.shadowPath = CGPath(rect: layer.bounds, transform: nil)
    guard case .home(let content, let thumbnails) = behind else { return }

    home.show(content, thumbnails: thumbnails)
    addSubview(home, positioned: .below, relativeTo: shown)
    home.isHidden = false
  }

  /// Slides the swiped view by `amount` of the area's width, right for Back. It moves by its layer's transform, since a web view
  /// whose frame moves keeps drawing where it was until the gesture ends.
  func swipe(_ amount: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    swiping?.view.layer?.setAffineTransform(CGAffineTransform(translationX: amount * bounds.width, y: 0))
    CATransaction.commit()
  }

  func endSwipe() {
    guard let swiping else { return }

    if let layer = swiping.view.layer {
      layer.setAffineTransform(.identity)
      layer.backgroundColor = swiping.background
      layer.shadowOpacity = 0
      layer.shadowPath = nil
    }

    self.swiping = nil

    if swiping.view !== home { home.isHidden = true }
  }
}
