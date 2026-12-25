import AppKit
import TheseusCore

/// One list in a sidebar's stack, over its own filter bar. The bar hides for a list that has none and while the window hides its filter
/// bars.
final class SidebarPane: NSViewController {
  /// The least room a list keeps in the stack.
  static let minimumHeight: CGFloat = 120
  let kind: SidebarKind
  let list: SidebarList
  private unowned let window: ProjectWindowState
  private let content: FilterBarContent?
  private let bar: SidebarFilterBar
  private var activation: SidebarActivation?
  private lazy var listAboveBar = list.view.bottomAnchor.constraint(equalTo: bar.topAnchor)
  private lazy var listToEdge = list.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
  /// The window's first responder is in the list or its bar, whether or not the window is key.
  var holdsFirstResponder: Bool { isViewLoaded && (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true }

  init(_ kind: SidebarKind, list: SidebarList, window: ProjectWindowState) {
    self.kind = kind
    self.list = list
    self.window = window
    content = list.barContent
    bar = SidebarFilterBar(newTitle: content?.new?.title, action: content?.new?.action)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarPane is built in code") }

  override func loadView() {
    view = NSView()
    addChild(list)
    list.view.translatesAutoresizingMaskIntoConstraints = false
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.onQuery = { [unowned self] query in list.query = query }
    view.addSubview(list.view)
    view.addSubview(bar)

    NSLayoutConstraint.activate([
      list.view.topAnchor.constraint(equalTo: view.topAnchor),
      list.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])

    if let content {
      if let new = content.new { bar.setNew(title: new.title, action: new.action, target: new.target) }

      bar.show(query: list.query, sortMenu: content.sortMenu, accessory: content.accessory, filterState: content.filterState)
    }

    keepCurrent(self) { $0.followFilterBar() }
  }

  /// Starts what the list does while it is on screen, and ends it when the list leaves.
  func setShown(_ shown: Bool) {
    guard shown != (activation != nil) else { return }

    guard shown else {
      activation = nil
      return
    }

    let activation = SidebarActivation(kind)
    self.activation = activation
    list.activate(activation)
  }

  func clearQuery() {
    list.query = ""
    bar.field.stringValue = ""
  }

  /// A hidden bar gives its room to the list, and clears its text, so no hidden search narrows the list.
  private func followFilterBar() {
    let shows = content != nil && window.showsFilterBar
    bar.isHidden = !shows
    (shows ? listToEdge : listAboveBar).isActive = false
    (shows ? listAboveBar : listToEdge).isActive = true
    guard !window.showsFilterBar, !list.query.isEmpty else { return }

    clearQuery()
  }
}
