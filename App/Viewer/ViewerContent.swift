import AppKit

/// The Viewer's large area: the selected page or file. Every live page's web view stays in it, hidden unless it is the one showing,
/// so each keeps its size.
final class ViewerContent: NSView {
  enum Showing {
    case page(LivePage)
    /// A page that has gone cold, as the last picture of it. A click loads it again.
    case still(ViewerItem, NSImage?)
    case file(URL)
    case nothing
  }

  let file = ViewerFileView()
  /// A click on a cold page's picture.
  var onLoad: () -> Void = {}
  /// The selected item's context menu, for a right click on a file or a cold page.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let placeholder = ViewerPlaceholder()
  private let still = ViewerThumbnailView()
  private var pages: [LivePage] = []

  init() {
    super.init(frame: .zero)

    for view in [file, placeholder, still] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      view.isHidden = true
      addSubview(view)
    }

    still.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(load)))
    placeholder.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(load)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerContent is built in code") }

  @objc private func load() { onLoad() }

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
    case .still(let item, let image):
      if let image {
        still.image = image
        shown = still
      } else {
        placeholder.show(symbol: "globe", title: item.label, detail: item.address)
      }
    case .file(let url):
      file.show(url)
      shown = file
    case .nothing:
      placeholder.show(symbol: "rectangle.on.rectangle", title: String(localized: .viewerEmpty))
    }

    for view in subviews where view.isHidden != (view !== shown) { view.isHidden = view !== shown }
  }
}
