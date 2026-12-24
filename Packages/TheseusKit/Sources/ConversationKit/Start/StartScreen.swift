import AppKit
import TheseusCore

/// What a blank conversation shows above its prompt: a panel for each handoff found, centered while they fit and scrolling when not.
/// It hides itself while it has nothing to show.
final class StartScreen: NSScrollView {
  private static let maxWidth = 520.0
  private static let margin = 24.0
  private let stack = NSStackView()
  /// Opens a handoff's file.
  var onOpen: (URL) -> Void = { _ in }
  /// Sends a prompt as if typed.
  var onSend: (String) -> Void = { _ in }

  var handoffs: [Handoff] = [] {
    didSet {
      guard handoffs != oldValue else { return }

      for view in stack.arrangedSubviews { view.removeFromSuperview() }

      for handoff in handoffs {
        let panel = HandoffPanel(handoff: handoff, open: { [unowned self] in onOpen($0) }, send: { [unowned self] in onSend($0) })
        stack.addArrangedSubview(panel)
        panel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }

      isHidden = handoffs.isEmpty
    }
  }

  init() {
    super.init(frame: .zero)
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    isHidden = true

    let document = FlippedView()
    document.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(stack)
    documentView = document

    let fill = stack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -Self.margin * 2)
    fill.priority = .defaultHigh
    // The document is only as tall as the panels need, and never shorter than the visible area.
    let fit = document.heightAnchor.constraint(equalTo: contentView.heightAnchor)
    fit.priority = .defaultLow

    NSLayoutConstraint.activate([
      document.topAnchor.constraint(equalTo: contentView.topAnchor),
      document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      document.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      document.heightAnchor.constraint(greaterThanOrEqualTo: contentView.heightAnchor),
      stack.centerXAnchor.constraint(equalTo: document.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxWidth),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: Self.margin),
      stack.topAnchor.constraint(greaterThanOrEqualTo: document.topAnchor, constant: Self.margin),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -Self.margin),
      fill,
      fit
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("StartScreen is built in code") }
}

/// Keeps the panels' top in view when they overflow and scroll.
private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}
