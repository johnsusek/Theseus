import AppKit
import TheseusCore

/// One sidebar list over its own filter bar, in the sidebar or in a window of its own. The bar hides for a list that has none and while
/// the project window hides its filter bars.
final class SidebarPane: NSViewController {
  let kind: SidebarKind
  let list: SidebarList
  private unowned let window: ProjectWindowState
  private lazy var content = list.barContent
  private lazy var bar = SidebarFilterBar(newTitle: content?.new?.title, action: content?.new?.action)
  private var activation: SidebarActivation?
  private lazy var listAboveBar = list.view.bottomAnchor.constraint(equalTo: bar.topAnchor)
  private lazy var listToEdge = list.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
  /// Small controls, as a list's own window shows them.
  private var isCompact = false {
    didSet { if isCompact != oldValue, isViewLoaded { sizeControls() } }
  }
  /// The keyboard is in the list or its bar.
  var holdsKeyboard: Bool {
    guard isViewLoaded, let window = view.window, window.isKeyWindow else { return false }

    return (window.firstResponder as? NSView)?.isDescendant(of: view) == true
  }

  init(_ kind: SidebarKind, list: SidebarList, window: ProjectWindowState) {
    self.kind = kind
    self.list = list
    self.window = window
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
    sizeControls()

    NSLayoutConstraint.activate([
      list.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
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

  private func sizeControls() {
    bar.controlSize = isCompact ? .small : .large
    (list as? SearchSidebar)?.isCompact = isCompact
  }

  /// Fills `parent` under `top`, wherever the pane was.
  func move(to parent: NSViewController, below top: NSLayoutYAxisAnchor, spacing: Double = 0, isCompact: Bool) {
    removeFromParent()
    self.isCompact = isCompact
    parent.addChild(self)
    view.isHidden = false
    view.translatesAutoresizingMaskIntoConstraints = false
    parent.view.addSubview(view)
    NSLayoutConstraint.activate([
      view.topAnchor.constraint(equalTo: top, constant: spacing),
      view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
      view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor)
    ])
  }

  /// Starts what the list does while it is on screen, and ends it when the list leaves.
  func setShown(_ shown: Bool) {
    guard shown != (activation != nil) else { return }

    guard shown else {
      activation = nil
      window.shownLists.remove(kind)
      return
    }

    let activation = SidebarActivation()
    self.activation = activation
    list.activate(activation)
    window.shownLists.insert(kind)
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
