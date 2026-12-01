import AppKit
import ClaudeWorkspace

/// The sessions popover: the window's sessions drawn as the sidebar draws them, with the popover's own sort, grouping and filters.
/// The filter field keeps the keyboard: arrows move the selection, Return or a click shows the session, Esc closes.
final class SessionPicker: NSViewController {
  let list = SessionSidebar()
  var onNew: () -> Void = {}
  var onDone: () -> Void = {}
  private lazy var bar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(newConversation(_:)), target: self)

  override func loadView() {
    view = NSView()
    addChild(list)

    for child in [list.view, bar] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      list.view.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
      list.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      list.view.bottomAnchor.constraint(equalTo: bar.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])

    bar.show(query: "", sortMenu: SidebarMenu.order.menu(.picker)) { (SidebarMenu.messageAge.menu(.picker), SidebarSettings.shared.pickerStyle.messageAge != nil) }
    bar.onQuery = { [unowned self] query in
      list.query = query
      fit()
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
    list.query = ""
    list.current = current
    list.selectCurrent()
  }

  func show(_ roots: [Session], style: SidebarStyle) {
    list.show(roots, style: style)
    fit()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(bar.field)
  }

  /// As tall as the rows, within limits.
  private func fit() {
    let height = min(max(list.rowsHeight + 16, 120) + bar.fittingSize.height, 560)
    preferredContentSize = NSSize(width: 360, height: height)
  }

  @objc private func newConversation(_ sender: Any?) { onNew() }
}
