import AppKit
import ClaudeWorkspace
import TheseusUI

/// The sessions popover: the window's sessions drawn as the sidebar draws them, with the popover's own sort, grouping and filters.
/// Its rows act like a menu's items. The filter field keeps the keyboard: arrows move the selection, Return or a click shows the
/// session, Esc closes, and Tab moves on to the bar's buttons.
final class SessionPicker: NSViewController {
  let list = SessionSidebar()
  var onNew: () -> Void = {}
  var onDone: () -> Void = {}
  private lazy var bar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(newConversation(_:)), target: self)
  private var roots: [Session] = []
  private var style = SidebarStyle.standard
  private var query = ""
  private let grip = PopoverHeightGrip(key: "SessionPickerHeight")

  override func loadView() {
    view = NSView()
    list.isMenu = true
    addChild(list)

    for child in [list.view, bar] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
      list.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.view.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
    ])
    grip.attach(to: view)
    bar.loopKeyViews()
    grip.onChange = { [unowned self] in fit() }

    bar.show(query: "", sortMenu: SidebarMenu.order.menu(.picker)) { (SidebarMenu.messageAge.menu(.picker), SidebarSettings.shared.pickerStyle.messageAge != nil) }
    bar.onQuery = { [unowned self] text in
      query = text
      refreshList()
    }
    bar.onCommand = { [unowned self] command in
      switch command {
      case #selector(NSResponder.moveUp(_:)): list.moveSelection(by: -1)
      case #selector(NSResponder.moveDown(_:)): list.moveSelection(by: 1)
      case #selector(NSResponder.insertNewline(_:)): list.openSelection()
      case #selector(NSResponder.cancelOperation(_:)):
        // Esc clears the filter first.
        guard bar.field.stringValue.isEmpty else { return false }

        onDone()
      default: return false
      }

      return true
    }
  }

  /// Each opening starts with an empty filter and `current` selected.
  func prepare(current: Session?) {
    loadViewIfNeeded()
    bar.field.stringValue = ""
    query = ""
    list.current = current
    list.selectCurrent()
  }

  func show(_ roots: [Session], style: SidebarStyle) {
    self.roots = roots
    self.style = style
    refreshList()
  }

  private func refreshList() {
    list.show(sidebarLayout(roots, style: style, query: query, now: .now), style: style, query: query)
    fit()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(bar.field)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    fit()
  }

  /// As tall as the rows, up to the grip's limit.
  private func fit() {
    guard let scroll = list.view as? NSScrollView else { return }

    let size = NSSize(width: 360, height: grip.height(rows: list.rowsHeight, in: scroll))
    if size != preferredContentSize { preferredContentSize = size }
  }

  @objc private func newConversation(_ sender: Any?) { onNew() }
}
