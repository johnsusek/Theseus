import AppKit

/// A sidebar row's own list over the selected item's detail, which the Projects and Settings windows show while the row is picked.
@MainActor
protocol SectionPane: NSViewController {
  /// The count beside the row in the sidebar, nil for none. The window reads it while observing, so an `@Observable` source keeps
  /// the badge current.
  var badge: Int? { get }
  /// The window's subtitle while the pane shows, read while observing like `badge`.
  var subtitle: String { get }
  /// The toolbar field's text, which the pane's list matches.
  func find(_ text: String)
  /// The sidebar picked the pane's row, which shows it in place of the window's other content.
  func didShow()
  /// The filters over the pane's table, nil for a section without any.
  var filterBar: PaneFilterBar? { get }
  /// The pane's list, whose selected row Back and Forward keep.
  var rowTable: RowSelecting { get }
}

extension SectionPane {
  func didShow() {}

  var filterBar: PaneFilterBar? { nil }

  /// What sits under the list, which the Projects window's Show Preview collapses as it does the conversations' preview.
  var detailItem: NSSplitViewItem? { (self as? NSSplitViewController)?.splitViewItems.last }
}

extension NSViewController {
  /// Fills this controller's view with `child`'s.
  func embed(_ child: NSViewController) {
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.topAnchor.constraint(equalTo: view.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
  }
}
