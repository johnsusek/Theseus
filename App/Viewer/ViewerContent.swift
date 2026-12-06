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

  init() {
    super.init(frame: .zero)

    for view in [file, home, placeholder] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      view.isHidden = true
      addSubview(view)
    }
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
    page.webView.frame = bounds
    page.webView.autoresizingMask = [.width, .height]
    page.webView.isHidden = true
    addSubview(page.webView, positioned: .below, relativeTo: nil)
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
}
