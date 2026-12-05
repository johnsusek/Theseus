import AppKit

/// A popover's list of meters, for the context ring and the plan usage ring: an optional header with a link at its trailing edge,
/// then each meter's title, detail and value on one line over a bar in its level's color.
final class MeterListController: NSViewController {
  var header: String? {
    didSet {
      if header != oldValue, isViewLoaded { build() }
    }
  }

  /// Opens in the browser from the header's trailing edge.
  var link: (title: String, url: URL)?

  var rows: [MeterRow] = [] {
    didSet {
      if rows != oldValue, isViewLoaded { build() }
    }
  }

  private let stack = NSStackView()

  override func loadView() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 16
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 18, right: 18)
    stack.widthAnchor.constraint(equalToConstant: 360).isActive = true
    view = stack
    build()
  }

  private func build() {
    for view in stack.arrangedSubviews { view.removeFromSuperview() }

    if let header {
      let title = label(header, color: .secondaryLabelColor)
      var line: [NSView] = [title]

      if let link {
        let button = NSButton(title: link.title, image: NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)!, target: self, action: #selector(openLink))
        button.isBordered = false
        button.imagePosition = .imageTrailing
        button.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button.contentTintColor = .labelColor
        line.append(button)
      }

      add(fillLine(line))
    }

    for row in rows {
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
        bar.setAccessibilityLabel(row.title)
        bar.setAccessibilityValue(row.value)
        column.addArrangedSubview(bar)
      }

      add(column)
    }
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
    view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true
  }

  private func label(_ text: String, color: NSColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: NSFont.systemFontSize)
    label.textColor = color
    return label
  }

  @objc private func openLink() {
    guard let link else { return }

    NSWorkspace.shared.open(link.url)
  }
}

/// A thin capsule filled from the leading edge to `fraction` in `color`, over a faint track.
final class MeterBar: NSView {
  var fraction = 0.0
  var color = NSColor.controlAccentColor

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 5) }

  override func draw(_ dirtyRect: NSRect) {
    let radius = bounds.height / 2
    NSColor.quaternaryLabelColor.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

    guard fraction > 0 else { return }

    var filled = bounds
    filled.size.width = max(bounds.height, bounds.width * min(fraction, 1))
    color.setFill()
    NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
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
