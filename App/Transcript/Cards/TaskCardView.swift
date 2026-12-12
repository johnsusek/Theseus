import AppKit
import TheseusCore

/// The task list in a bordered card: done, in progress with a spinner, waiting on agents or sessions, and not started.
/// A waiting step says under it how many of its agents still run, and a step handed to a session names it: "engine-images · Done".
final class TaskCardView: NSView, CardContent {
  private static let padding = 12.0
  private static let rowHeight = 17.0
  private static let noteHeight = 15.0
  private static let rowSpacing = 7.0
  private static let sessionHeight = 22.0
  private var rows: [(icon: NSView, label: NSTextField, session: (dot: NSImageView, label: NSTextField)?, note: NSTextField?)] = []

  override var isFlipped: Bool { true }

  init(steps: [PlanStep]) {
    super.init(frame: .zero)

    for step in steps {
      let label = NSTextField(labelWithString: step.title)
      let icon: NSView
      var note: NSTextField?
      var session: (dot: NSImageView, label: NSTextField)?

      label.font = NSFont.systemFont(ofSize: 13)
      label.textColor = step.state == .running || step.state == .waiting ? .labelColor : .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      label.isSelectable = true

      if step.state == .running {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        spinner.setAccessibilityLabel(String(localized: .tasksInProgress))
        icon = spinner
      } else {
        let symbols: [PlanStep.State: (String, String)] = [.done: ("checkmark.circle.fill", String(localized: .tasksDone)), .waiting: ("ellipsis.circle", String(localized: .tasksWaiting)), .pending: ("circle.dashed", String(localized: .tasksNotStarted))]
        let (symbol, description) = symbols[step.state] ?? ("circle.dashed", String(localized: .tasksNotStarted))
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image.contentTintColor = .secondaryLabelColor
        image.toolTip = description
        icon = image
      }

      if let (name, isWorking) = step.session {
        let dot = NSImageView()
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: statusDotSize, weight: .regular))
        dot.contentTintColor = isWorking ? .controlAccentColor : .systemGreen
        let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        text.append(NSAttributedString(string: " \u{B7} " + String(localized: isWorking ? .tasksWorking : .tasksDone), attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        let field = NSTextField(labelWithAttributedString: text)
        field.lineBreakMode = .byTruncatingTail
        addSubview(dot)
        addSubview(field)
        session = (dot, field)
      }

      if let text = step.note {
        let field = NSTextField(labelWithString: text)
        field.font = NSFont.systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        addSubview(field)
        note = field
      }

      addSubview(icon)
      addSubview(label)
      rows.append((icon, label, session, note))
    }

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .tasksLabel))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TaskCardView is built in code") }

  func height(for width: CGFloat) -> CGFloat {
    Self.padding * 2 + rows.reduce(0) { $0 + Self.rowHeight + ($1.session == nil ? 0 : Self.sessionHeight) + ($1.note == nil ? 0 : Self.noteHeight) } + CGFloat(max(rows.count - 1, 0)) * Self.rowSpacing
  }

  override func layout() {
    super.layout()

    var top = Self.padding
    let width = max(bounds.width - Self.padding * 2 - 24, 0)

    for row in rows {
      row.icon.frame = NSRect(x: Self.padding, y: top, width: 16, height: Self.rowHeight)
      row.label.frame = NSRect(x: Self.padding + 24, y: top, width: width, height: Self.rowHeight)
      top += Self.rowHeight

      if let session = row.session {
        session.dot.frame = NSRect(x: Self.padding + 26, y: top + 5, width: 7, height: Self.rowHeight)
        session.label.frame = NSRect(x: Self.padding + 38, y: top + 5, width: max(width - 14, 0), height: Self.rowHeight)
        top += Self.sessionHeight
      }

      if let note = row.note {
        note.frame = NSRect(x: Self.padding + 24, y: top, width: width, height: Self.noteHeight)
        top += Self.noteHeight
      }

      top += Self.rowSpacing
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
    NSColor.separatorColor.setStroke()
    border.stroke()
  }
}
