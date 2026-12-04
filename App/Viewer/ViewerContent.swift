import AppKit

/// The Viewer's large area: the selected page or file. Every live page's web view stays in it, hidden unless it is the one showing,
/// so each keeps its size. The grid's bar covers its bottom edge, which pages scroll under.
final class ViewerContent: NSView {
  enum Showing {
    case page(LivePage)
    /// A page that has gone cold while its Viewer is off screen. It loads again when the Viewer shows.
    case cold(ViewerItem)
    case file(URL)
    case nothing
  }

  let file = ViewerFileView()
  /// The selected item's context menu, for a right click on a file or a cold page.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let placeholder = ViewerPlaceholder()
  private var pages: [LivePage] = []

  /// How much of the bottom edge the grid's bar covers.
  var bottomInset = 0.0 {
    didSet {
      guard bottomInset != oldValue else { return }

      for page in pages { page.webView.obscuredContentInsets.bottom = bottomInset }

      file.bottomInset = bottomInset
      needsLayout = true
    }
  }

  init() {
    super.init(frame: .zero)

    file.frame = bounds
    file.autoresizingMask = [.width, .height]

    for view in [file, placeholder] as [NSView] {
      view.isHidden = true
      addSubview(view)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerContent is built in code") }

  /// The placeholder centers in what the bar leaves showing.
  override func layout() {
    super.layout()
    placeholder.frame = NSRect(x: 0, y: bottomInset, width: bounds.width, height: max(bounds.height - bottomInset, 0))
  }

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
    page.webView.obscuredContentInsets.bottom = bottomInset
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
    case .nothing:
      placeholder.show(symbol: "rectangle.on.rectangle", title: String(localized: .viewerEmpty))
    }

    for view in subviews where view.isHidden != (view !== shown) { view.isHidden = view !== shown }
  }
}
