import AppKit

/// A sidebar row's own list over the selected item's detail, which the Projects window shows while the row is picked. It lists one
/// project's things when the sidebar picks the row under that project.
@MainActor
protocol SectionPane: NSViewController {
  /// The path of the project whose things list, nil for every project's.
  var scope: String? { get set }
  /// How many things the project at `path` has, or every project when nil, for the count beside the row in the sidebar. Nil for a
  /// section that counts nothing, whose row always lists. The window reads it while observing, so an `@Observable` source keeps the
  /// count current.
  func count(in path: String?) -> Int?
  /// The window's subtitle while the pane shows, read while observing like the count.
  var subtitle: String { get }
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
