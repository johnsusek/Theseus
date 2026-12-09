import AppKit

/// A project window's sidebar: the projects column, while it shows, beside the lists of the project on screen. The column is a plain
/// split view's first pane rather than a split view item of the window, so the toolbar's tracking separator and the window's saved
/// panel widths keep their shape. Swapping projects swaps the holder's one child; the other projects' lists stay alive.
final class SidebarColumns: NSViewController, NSSplitViewDelegate {
  private static let widthKey = "ProjectColumnWidth"
  static let widths = 140.0...260.0
  /// The column's width, one for every window.
  static var columnWidth: Double {
    get { UserDefaults.standard.object(forKey: widthKey) as? Double ?? 180 }
    set { UserDefaults.standard.set(newValue, forKey: widthKey) }
  }
  /// The narrowest the lists beside the column get.
  static let listsMinimum = 220.0
  let column: ProjectColumn
  /// Runs after a drag of the column's divider.
  var onColumnResize: () -> Void = {}
  private let split = NSSplitView()
  private let holder = NSView()
  private(set) var container: SidebarContainer
  private var isPlacing = false

  init(column: ProjectColumn, container: SidebarContainer) {
    self.column = column
    self.container = container
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarColumns is built in code") }

  var showsColumn: Bool { column.isViewLoaded && column.view.superview === split }
  /// The column's width and its divider's, while it shows.
  var columnSpan: Double { showsColumn ? column.view.frame.width + split.dividerThickness : 0 }

  override func loadView() {
    split.isVertical = true
    split.dividerStyle = .thin
    split.delegate = self
    split.addArrangedSubview(holder)
    split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
    view = split
    addChild(column)
    place(container)
  }

  private func place(_ child: SidebarContainer) {
    addChild(child)
    child.view.frame = holder.bounds
    child.view.autoresizingMask = [.width, .height]
    holder.addSubview(child.view)
  }

  /// Puts `container` in the holder in place of the one there.
  func show(_ container: SidebarContainer) {
    guard container !== self.container else { return }

    let old = self.container
    self.container = container
    guard isViewLoaded else { return }

    old.view.removeFromSuperview()
    old.removeFromParent()
    place(container)
  }

  /// Adds the column at the left edge at its remembered width, or takes it away.
  func showColumn(_ shows: Bool) {
    _ = view
    guard shows != showsColumn else { return }

    isPlacing = true
    defer { isPlacing = false }

    guard shows else { return split.removeArrangedSubview(column.view) }

    split.insertArrangedSubview(column.view, at: 0)
    split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
    split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
    split.adjustSubviews()
    split.setPosition(Self.columnWidth, ofDividerAt: 0)
  }

  func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { Self.widths.lowerBound }

  func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
    min(Self.widths.upperBound, splitView.bounds.width - splitView.dividerThickness - Self.listsMinimum)
  }

  func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

  /// A drag of the column's divider sets the width every window's column takes.
  func splitViewDidResizeSubviews(_ notification: Notification) {
    guard !isPlacing, showsColumn, notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }

    Self.columnWidth = column.view.frame.width
    onColumnResize()
  }
}
