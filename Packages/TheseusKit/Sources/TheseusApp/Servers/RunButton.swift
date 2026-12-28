import AppKit
import TheseusUI

/// The end of a Run list row: Start, or Stop for an entry that runs, while the pointer is over the row.
final class RunButton: NSView {
  /// Runs when Start or Stop is clicked.
  var onClick: () -> Void = {}
  private lazy var button = SymbolButton(symbol: "play.fill", label: String(localized: .serverStart), target: self, action: #selector(click))
  private lazy var hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)

  init() {
    super.init(frame: .zero)
    button.controlSize = .small
    button.isHidden = true
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("RunButton is built in code") }

  /// Shows what a click does to `entry`, while the pointer is over `cell`.
  func show(_ entry: WindowServers.Entry, in cell: NSView) {
    let title = String(localized: entry.isRunning ? .serverStop : .serverStart)
    button.image = NSImage(systemSymbolName: entry.isRunning ? "stop.fill" : "play.fill", accessibilityDescription: title)
    button.toolTip = title

    if !cell.trackingAreas.contains(hoverArea) { cell.addTrackingArea(hoverArea) }
  }

  override func mouseEntered(with event: NSEvent) { button.isHidden = false }

  override func mouseExited(with event: NSEvent) { button.isHidden = true }

  /// A row taken out from under the pointer gets no exit.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window == nil { button.isHidden = true }
  }

  @objc private func click() { onClick() }
}
