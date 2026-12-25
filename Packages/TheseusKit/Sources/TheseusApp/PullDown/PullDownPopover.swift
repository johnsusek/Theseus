import AppKit
import TheseusUI

/// A list a `PullDownPopover` shows under its filter bar. The popover drives the table's rows like a menu's items, so the list draws
/// them with `MenuRowView` or its own emphasized row view, and calls `fitPullDown()` after its rows change.
@MainActor
protocol PullDownList: NSViewController {
  /// The list's table; the controller's view is the scroll view around it.
  var table: NSTableView { get }
  /// The bar above the rows, which the list fills and listens to.
  var bar: SidebarFilterBar { get }
  /// Whether `row` can be picked, which a header cannot.
  func canPick(_ row: Int) -> Bool
  /// Acts on `row`, after the popover closed.
  func pick(_ row: Int)
}

extension PullDownList {
  /// Sizes the popover to the rows again.
  func fitPullDown() { (parent as? PullDownContent)?.fit() }
}

/// A list that pulls down from a button in a popover and acts like a menu: the pointer highlights the row under it, a press on the
/// button can drag to a row and release to pick it, and a click picks. The filter bar keeps the keyboard: arrows move the highlight,
/// Return picks, Esc clears the filter and then closes, and Tab moves on to the bar's buttons. The popover is as tall as its rows, up
/// to a height dragged at its bottom edge, and as wide as dragged at its sides, both saved under keys starting with `key`. A second
/// press on the button closes it.
@MainActor
final class PullDownPopover: NSObject, NSPopoverDelegate {
  private let width: CGFloat
  private let key: String
  private var popover: NSPopover?
  private weak var anchor: PullDownButton?
  private var anchorShowsBorderOnHover = false

  init(width: CGFloat, key: String) {
    self.width = width
    self.key = key
  }

  /// The list on screen, nil while the popover is closed.
  var list: (any PullDownList)? { (popover?.contentViewController as? PullDownContent)?.list }

  /// Shows the list `make` builds hanging from `anchor`, or from the top middle of `window` without one, or closes the popover when
  /// it is open. The anchor keeps its bezel, lit, while the popover shows.
  func toggle(from anchor: PullDownButton?, in window: NSWindow, make: () -> any PullDownList) {
    if let popover { return popover.close() }

    let content = PullDownContent(list: make(), width: width, key: key)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = content
    popover.delegate = self
    content.onDone = { [weak popover] in popover?.close() }
    self.popover = popover
    self.anchor = anchor

    if let anchor {
      anchorShowsBorderOnHover = anchor.showsBorderOnlyWhileMouseInside
      anchor.showsBorderOnlyWhileMouseInside = false
      anchor.showsPullDown = true
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
    } else if let view = window.contentView {
      popover.show(relativeTo: NSRect(x: view.bounds.midX, y: window.contentLayoutRect.maxY - 1, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    content.trackPress()
  }

  func close() { popover?.close() }

  /// A press on the anchor goes through to it, so its action closes the popover instead of closing and reopening it.
  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    guard let anchor, let event = NSApp.currentEvent, event.type == .leftMouseDown, let frame = event.window?.contentView?.superview else { return true }

    return frame.hitTest(event.locationInWindow)?.isDescendant(of: anchor) != true
  }

  /// Forgets the popover as it starts closing rather than once it has, so a press during the close animation, or on another button
  /// whose press closed it, opens a new one.
  func popoverWillClose(_ notification: Notification) {
    guard notification.object as? NSPopover === popover else { return }

    anchor?.showsBorderOnlyWhileMouseInside = anchorShowsBorderOnHover
    anchor?.showsPullDown = false
    anchor = nil
    popover = nil
  }
}

/// The popover's view: the list's bar, its rows, and resize grips along the bottom and side edges.
final class PullDownContent: NSViewController {
  let list: any PullDownList
  var onDone: () -> Void = {}
  private let heightGrip: PopoverResizeGrip
  private let sideGrips: [PopoverResizeGrip]
  private var pointer: PointerSelection?

  private var table: NSTableView { list.table }

  init(list: any PullDownList, width: CGFloat, key: String) {
    self.list = list
    heightGrip = PopoverResizeGrip(edge: .bottom, key: key + "Height", fallback: 560)
    sideGrips = [.leading, .trailing].map { PopoverResizeGrip(edge: $0, key: key + "Width", fallback: width) }
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PullDownContent is built in code") }

  override func loadView() {
    view = NSView()
    addChild(list)
    let bar = list.bar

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

    for grip in sideGrips + [heightGrip] {
      grip.attach(to: view)
      grip.onChange = { [unowned self] in fit() }
    }

    bar.loopKeyViews()
    bar.onCommand = { [unowned self] command in
      switch command {
      case #selector(NSResponder.moveUp(_:)): moveHighlight(by: -1)
      case #selector(NSResponder.moveDown(_:)): moveHighlight(by: 1)
      case #selector(NSResponder.insertNewline(_:)): pick(table.selectedRow)
      case #selector(NSResponder.cancelOperation(_:)):
        // Esc clears the filter first.
        guard bar.field.stringValue.isEmpty else { return false }

        onDone()
      default: return false
      }

      return true
    }
    // A click in the rows leaves the keyboard in the filter field, where arrows, Return and Esc drive the pull-down.
    table.refusesFirstResponder = true
    table.target = self
    table.action = #selector(clickRow(_:))
    pointer = PointerSelection(table) { [unowned self] row in highlight(row) }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(list.bar.field)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    fit()
  }

  /// As wide as the side grips say, and as tall as the rows up to the bottom grip's limit.
  func fit() {
    guard isViewLoaded, let scroll = table.enclosingScrollView else { return }

    let count = table.numberOfRows
    let rows = count == 0 ? 0 : table.rect(ofRow: count - 1).maxY
    let size = NSSize(width: sideGrips[0].value, height: heightGrip.height(rows: rows, in: scroll))
    if size != preferredContentSize { preferredContentSize = size }
  }

  /// Lets a press on the button that opened the popover drag to a row and pick it on release.
  func trackPress() { trackMenuPress(in: table, select: highlight, open: { pick(table.selectedRow) }) }

  private func highlight(_ row: Int) {
    guard list.canPick(row) else { return }

    table.selectRowIndexes([row], byExtendingSelection: false)
  }

  /// Moves the highlight to the pickable row `step` rows away, or to the first or last one when none is highlighted.
  private func moveHighlight(by step: Int) {
    let rows = (0..<table.numberOfRows).filter(list.canPick)

    guard let first = rows.first, let last = rows.last else { return }

    let index = rows.firstIndex(of: table.selectedRow).map { $0 + step }
    let row = index.map { rows[min(max($0, 0), rows.count - 1)] } ?? (step > 0 ? first : last)
    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  @objc private func clickRow(_ sender: Any?) { pick(table.clickedRow) }

  private func pick(_ row: Int) {
    guard row >= 0, list.canPick(row) else { return }

    onDone()
    list.pick(row)
  }
}
