import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The bar under the jump bar: a button for each conversation the window showed, the one on screen first and the rest by when they
/// were last on screen. Buttons that don't fit drop off the end.
final class HistoryBar: NSSplitViewItemAccessoryViewController, NSMenuDelegate {
  private let row = NSStackView()
  var onPick: (Session) -> Void = { _ in }
  var menuItems: (Session) -> [NSMenuItem] = { _ in [] }

  override init(nibName: NSNib.Name?, bundle: Bundle?) {
    super.init(nibName: nibName, bundle: bundle)
    automaticallyAppliesContentInsets = false

    // Soft, so the toolbar's fade runs on through the bar instead of stopping at its edge.
    if #available(macOS 26.1, *) { preferredScrollEdgeEffectStyle = .soft }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("HistoryBar is built in code") }

  override func loadView() {
    row.orientation = .horizontal
    row.spacing = 2
    row.alignment = .firstBaseline
    row.detachesHiddenViews = true
    row.translatesAutoresizingMaskIntoConstraints = false
    let bar = NSView()
    bar.addSubview(row)

    NSLayoutConstraint.activate([
      bar.heightAnchor.constraint(equalToConstant: 28),
      row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
      row.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
      row.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
    ])
    view = bar
  }

  /// `sessions` most recent first; the first is the one on screen, whose bezel always shows. Buttons already in the row slide to their
  /// new places, and a new one slides in from the left.
  func show(_ sessions: [Session], current: Session?) {
    let order = sessions.map(ObjectIdentifier.init)
    let isFirstFill = shown.isEmpty
    var added: [NSButton] = []
    let views = sessions.enumerated().map { offset, session in
      let id = ObjectIdentifier(session)
      let button = buttons[id] ?? makeButton()

      if buttons[id] == nil { added.append(button) }

      buttons[id] = button
      button.title = session.rowTitle
      button.showsBorderOnlyWhileMouseInside = session !== current
      button.tag = offset
      return button
    }

    buttons = buttons.filter { order.contains($0.key) }
    shown = zip(order, sessions).map { ($0, $1) }
    refreshMarks(sessions)
    row.setViews(views, in: .leading)

    // Later buttons give way first when the row runs out of room.
    for (offset, button) in views.enumerated() {
      row.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: Float(999 - offset)), for: button)
      button.setContentCompressionResistancePriority(.defaultLow - Float(offset), for: .horizontal)
    }

    guard !isFirstFill, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, view.window != nil else { return }

    for button in added {
      let size = button.fittingSize
      button.frame = NSRect(x: -size.width, y: (row.bounds.height - size.height) / 2, width: size.width, height: size.height)
      button.alphaValue = 0
    }

    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.25
      context.allowsImplicitAnimation = true
      row.layoutSubtreeIfNeeded()

      for button in added { button.animator().alphaValue = 1 }
    }
  }

  private func refreshMarks(_ sessions: [Session]) {
    for session in sessions {
      guard let button = buttons[ObjectIdentifier(session)] else { continue }

      var mark = SessionMark(session)?.mark
      let isDot = mark?.size == Mark.dotSize
      mark?.size = isDot ? 5 : 9

      // A symbol image pulls the title onto its own baseline, which for a dot this small sits the title low in the bezel.
      button.image = mark?.image.map { symbol in NSImage(size: symbol.size, flipped: false) { rect in symbol.draw(in: rect); return true } }
      button.toolTip = mark?.label
    }
  }

  private func makeButton() -> NSButton {
    let button = NSButton(title: "", target: self, action: #selector(pick(_:)))
    button.bezelStyle = .automatic
    button.controlSize = .small
    button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    button.borderShape = .roundedRectangle
    button.prefersCompactControlSizeMetrics = true
    button.imagePosition = .imageLeading
    button.lineBreakMode = .byTruncatingTail
    // A row out of room squeezes a title no further than a few letters before it drops the button; without the floor it squeezed one
    // down to an empty bezel.
    button.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    button.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
    button.menu = NSMenu()
    button.menu?.delegate = self
    return button
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let entry = shown.first(where: { buttons[$0.id]?.menu === menu }) else { return menu.removeAllItems() }

    menu.items = menuItems(entry.session)
  }

  private var buttons: [ObjectIdentifier: NSButton] = [:]
  private var shown: [(id: ObjectIdentifier, session: Session)] = []

  @objc private func pick(_ sender: NSButton) {
    guard shown.indices.contains(sender.tag) else { return }

    onPick(shown[sender.tag].session)
  }
}
