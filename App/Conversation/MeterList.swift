import AppKit
import TheseusUI

/// A button at the trailing edge of a meter list's first line.
struct MeterListAction {
  var title: String
  var symbol: String?
  var run: () -> Void
}

/// A popover's list of meters, for the context ring and the plan usage ring: an optional header with an action at its trailing edge,
/// then each meter's title, detail and value on one line over a bar in its level's color.
final class MeterListController: NSViewController {
  var header: String? {
    didSet {
      if header != oldValue, isViewLoaded { build() }
    }
  }

  var action: MeterListAction?

  var isActionEnabled = true {
    didSet { actionButton?.isEnabled = isActionEnabled }
  }

  var rows: [MeterRow] = [] {
    didSet {
      if rows != oldValue, isViewLoaded { build() }
    }
  }

  /// A line under the meters.
  var note: String? {
    didSet {
      if note != oldValue, isViewLoaded { build() }
    }
  }

  /// The popover's margins. Settings, whose form row has its own, sets them to zero.
  var insets = NSEdgeInsets(top: 16, left: 18, bottom: 18, right: 18)

  var width = 360.0 {
    didSet { widthConstraint?.constant = width }
  }

  private let stack = NSStackView()
  private weak var actionButton: NSButton?
  private var widthConstraint: NSLayoutConstraint?

  override func loadView() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 16
    stack.edgeInsets = insets
    widthConstraint = stack.widthAnchor.constraint(equalToConstant: width)
    widthConstraint?.isActive = true
    view = stack
    build()
  }

  private func build() {
    for view in stack.arrangedSubviews { view.removeFromSuperview() }

    if header != nil || action != nil {
      var line: [NSView] = [label(header ?? "", color: .secondaryLabelColor)]

      if let action {
        let button = NSButton(title: action.title, target: self, action: #selector(runAction))
        button.image = action.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        button.isBordered = false
        button.imagePosition = .imageTrailing
        button.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button.contentTintColor = .labelColor
        button.isEnabled = isActionEnabled
        actionButton = button
        line.append(button)
      }

      add(fillLine(line))
    }

    var previous: MeterRow?

    for row in rows {
      // Rows without a bar, such as what fills the context, read as one list.
      if row.fraction == nil, let previous, let last = stack.arrangedSubviews.last { stack.setCustomSpacing(previous.fraction == nil ? 6 : 12, after: last) }

      previous = row
      let title = label(row.title, color: .labelColor)
      let value = label(row.value, color: .secondaryLabelColor)
      title.lineBreakMode = .byTruncatingTail
      value.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      let line = fillLine([title] + (row.detail.map { [label($0, color: .secondaryLabelColor)] } ?? []) + [value])
      line.spacing = 10
      let column = NSStackView(views: [line])
      column.orientation = .vertical
      column.alignment = .width
      column.spacing = 8

      if let fraction = row.fraction {
        let bar = MeterBar()
        bar.fraction = fraction
        bar.color = row.level.color
        bar.marker = row.projected
        bar.setAccessibilityLabel(row.title)
        bar.setAccessibilityValue(row.value)
        column.addArrangedSubview(bar)
      }

      if let pace = row.pace {
        let line = label(pace, color: .secondaryLabelColor)
        line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        column.addArrangedSubview(line)
      }

      add(column)
    }

    guard let note else { return }

    let line = NSTextField(wrappingLabelWithString: note)
    line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    line.textColor = .secondaryLabelColor
    add(line)
  }

  /// A line whose first view takes the slack, so it sits at the leading edge and the rest at the trailing edge.
  private func fillLine(_ views: [NSView]) -> NSStackView {
    let line = NSStackView(views: views)
    line.distribution = .fill

    for (index, view) in views.enumerated() {
      view.setContentHuggingPriority(index == 0 ? .init(1) : .defaultHigh, for: .horizontal)
      view.setContentCompressionResistancePriority(index == 0 ? .defaultLow : .required, for: .horizontal)
    }

    return line
  }

  private func add(_ view: NSView) {
    stack.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(insets.left + insets.right)).isActive = true
  }

  private func label(_ text: String, color: NSColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: NSFont.systemFontSize)
    label.textColor = color
    return label
  }

  @objc private func runAction() { action?.run() }
}

/// A thin capsule filled from the leading edge to `fraction` in `color`, over a faint track, with an optional dot at `marker`.
final class MeterBar: NSView {
  private static let dot = 7.0
  var fraction = 0.0
  var color = NSColor.controlAccentColor
  var marker: Double?

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: marker == nil ? 5 : Self.dot) }

  override func draw(_ dirtyRect: NSRect) {
    let track = NSRect(x: 0, y: bounds.midY - 2.5, width: bounds.width, height: 5)
    let radius = track.height / 2
    NSColor.quaternaryLabelColor.setFill()
    NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

    if fraction > 0 {
      var filled = track
      filled.size.width = max(track.height, track.width * min(fraction, 1))
      color.setFill()
      NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }

    guard let marker else { return }

    let x = min(max(bounds.width * marker, Self.dot / 2), bounds.width - Self.dot / 2)
    NSColor.secondaryLabelColor.setFill()
    NSBezierPath(ovalIn: NSRect(x: x - Self.dot / 2, y: bounds.midY - Self.dot / 2, width: Self.dot, height: Self.dot)).fill()
  }
}

/// A popover that one control opens, which a second click on that control closes. The transient popover lets a mouse-down on the
/// view that opened it through, so the control's action closes it instead of closing and reopening it.
@MainActor
final class ControlPopover: NSObject, NSPopoverDelegate {
  private(set) var popover: NSPopover?
  /// The view under the click that opened the popover, nil when a key or menu command opened it.
  private weak var opener: NSView?
  var onClose: () -> Void = {}

  /// Shows `controller` through `show`, or closes the popover when it is open.
  func open(_ controller: NSViewController, show: (NSPopover) -> Void) {
    if let popover {
      popover.close()
      return
    }

    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.delegate = self
    self.popover = popover
    opener = Self.clickedView()
    show(popover)
  }

  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    guard let opener, let clicked = Self.clickedView() else { return true }

    return !clicked.isDescendant(of: opener)
  }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
    opener = nil
    onClose()
  }

  /// The view under the current left click in its window, toolbar included.
  private static func clickedView() -> NSView? {
    guard let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp, let frame = event.window?.contentView?.superview else { return nil }

    return frame.hitTest(event.locationInWindow)
  }
}
