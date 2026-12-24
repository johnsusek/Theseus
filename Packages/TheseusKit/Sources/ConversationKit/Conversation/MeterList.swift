import AppKit
import TheseusUI

/// A button at the trailing edge of a meter list's first line.
package struct MeterListAction {
  var title: String
  var symbol: String?
  var run: () -> Void

  package init(title: String, symbol: String? = nil, run: @escaping () -> Void) {
    self.title = title
    self.symbol = symbol
    self.run = run
  }
}

/// A popover's list of meters, for the context gauge and the plan usage ring: an optional header with an action at its trailing edge,
/// then each meter's title, detail and value on one line over a bar in its level's color.
package final class MeterListController: NSViewController {
  package var header: String? {
    didSet {
      if header != oldValue, isViewLoaded { build() }
    }
  }

  package var action: MeterListAction?

  var isActionEnabled = true {
    didSet { actionButton?.isEnabled = isActionEnabled }
  }

  package var rows: [MeterRow] = [] {
    didSet {
      if rows != oldValue, isViewLoaded { build() }
    }
  }

  /// A line under the meters.
  package var note: String? {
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

  package override func loadView() {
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
        let bar = NSLevelIndicator()
        bar.levelIndicatorStyle = .continuousCapacity
        bar.maxValue = 1
        bar.doubleValue = min(fraction, 1)
        bar.fillColor = row.level.color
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

/// A popover that one control opens, which a second click on that control closes. The transient popover lets a mouse-down on the
/// view that opened it through, so the control's action closes it instead of closing and reopening it.
@MainActor
package final class ControlPopover: NSObject, NSPopoverDelegate {
  package private(set) var popover: NSPopover?
  /// The view under the click that opened the popover, nil when a key or menu command opened it.
  private weak var opener: NSView?

  /// Shows `controller` through `show`, or closes the popover when it is open.
  package func open(_ controller: NSViewController, show: (NSPopover) -> Void) {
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

  package func popoverShouldClose(_ popover: NSPopover) -> Bool {
    guard let opener, let clicked = Self.clickedView() else { return true }

    return !clicked.isDescendant(of: opener)
  }

  package func popoverDidClose(_ notification: Notification) {
    popover = nil
    opener = nil
  }

  /// The view under the current left click in its window, toolbar included.
  private static func clickedView() -> NSView? {
    guard let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp, let frame = event.window?.contentView?.superview else { return nil }

    return frame.hitTest(event.locationInWindow)
  }
}
