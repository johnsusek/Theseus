import AppKit

/// What the prompt's row shows of the conversation's picks. A nil title hides its pull-down.
struct PromptPicks: Equatable {
  var mode: String?
  var isBypass = false
  var model: String?
  var effort: String?
  var isFast = false
  var canPick = false
}

/// The row under the prompt's draft: Attach and Permissions at the leading edge; Model, Effort, the fast mode bolt, the context ring
/// and Send or Stop at the trailing edge.
final class PromptBar: NSView, NSMenuDelegate {
  static let height = 28.0
  let attach = SymbolButton()
  let send = SymbolButton()
  /// How full the context is. A click opens its popover.
  let meter = SymbolButton()
  private let mode = PromptBar.pullDown(.mode, label: .conversationSettingsPermissions)
  private let model = PromptBar.pullDown(.model, label: .menuSessionModel)
  private let effort = PromptBar.pullDown(.effort, label: .menuSessionEffort)
  /// Shows only while fast mode is on, which the Model pull-down turns on and off.
  private let fast = NSImageView()
  /// The items each pull-down lists after its title item.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }
  /// An accent capsule behind Model and Effort, shown for a moment after a shortcode changed them.
  private let badgeFill = NSView()
  private var isBadged = false
  private var badgeEnd: Task<Void, Never>?

  /// Nil hides the pickers and the bolt: another app has the session open.
  var picks: PromptPicks? {
    didSet { if picks != oldValue { showPicks() } }
  }

  /// Hidden until the session has reported its context.
  var context = ContextMeter() {
    didSet {
      guard context != oldValue else { return }

      let tooltip = context.tooltip()
      meter.isHidden = context.max == 0
      meter.image = usageRing(context.fraction, color: .secondaryLabelColor, label: tooltip)
      meter.toolTip = tooltip
      meter.setAccessibilityValue(tooltip)
    }
  }

  init() {
    super.init(frame: .zero)
    let small = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 2, weight: .medium)

    attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: .promptAttach))?.withSymbolConfiguration(small)
    attach.toolTip = String(localized: .promptAttach)
    fast.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: String(localized: .menuSessionFastMode))?.withSymbolConfiguration(small)
    fast.contentTintColor = .controlAccentColor
    fast.toolTip = String(localized: .menuSessionFastMode)

    meter.isHidden = true
    meter.setAccessibilityLabel(String(localized: .promptContext))

    for button in [attach, meter, send] {
      button.isBordered = false
      button.controlSize = .small
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
    }

    for popUp in [mode, model, effort] { popUp.menu?.delegate = self }

    // The model's name gives way first when the field is narrow.
    model.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    let leading = NSStackView(views: [attach, mode])
    let trailing = NSStackView(views: [model, effort, fast, meter, send])

    // Spacings even out the visible gaps around the pull-downs' 3.5pt leading and 6pt trailing padding, matching Attach to
    // Permissions, while Model and Effort pull together.
    leading.spacing = 6
    trailing.spacing = 8
    trailing.setCustomSpacing(4, after: effort)

    badgeFill.wantsLayer = true
    badgeFill.alphaValue = 0
    addSubview(badgeFill)

    for stack in [leading, trailing] {
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
    }

    NSLayoutConstraint.activate([
      leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      leading.centerYAnchor.constraint(equalTo: centerYAnchor),
      trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
      trailing.leadingAnchor.constraint(greaterThanOrEqualTo: leading.trailingAnchor, constant: 6),
      heightAnchor.constraint(equalToConstant: Self.height)
    ])

    showPicks()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptBar is built in code") }

  /// A borderless pull-down whose title is its menu's first item.
  private static func pullDown(_ kind: SessionMenu, label: LocalizedStringResource) -> NSPopUpButton {
    let popUp = NSPopUpButton(frame: .zero, pullsDown: true)
    popUp.isBordered = false
    popUp.controlSize = .small
    popUp.tag = kind.rawValue
    popUp.addItem(withTitle: "")
    popUp.setAccessibilityLabel(String(localized: label))
    popUp.toolTip = String(localized: label)
    (popUp.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
    (popUp.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
    return popUp
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let popUp = [mode, model, effort].first(where: { $0.menu === menu }), let kind = SessionMenu(rawValue: popUp.tag), let title = menu.items.first else { return }

    menu.items = [title] + menuItems(kind)
  }

  /// Only the main window's Bypass has color.
  func windowActiveChanged() { showPicks() }

  /// Send while there is a draft to send, Stop while a turn runs and the draft is empty.
  func showSend(stops: Bool, canSend: Bool) {
    let label = String(localized: stops ? .promptStop : .promptSend)
    let symbol = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
    send.image = NSImage(systemSymbolName: stops ? "stop.circle.fill" : "arrow.up.circle.fill", accessibilityDescription: label)?.withSymbolConfiguration(symbol)
    send.contentTintColor = stops ? .secondaryLabelColor : .controlAccentColor
    send.toolTip = label
    send.isEnabled = stops || canSend
  }

  private func showPicks() {
    let picks = picks ?? PromptPicks()
    let color = picks.isBypass && window?.isMainWindow == true ? NSColor.systemRed : .secondaryLabelColor

    title(mode, picks.mode, color: color)
    let pickColor = isBadged ? NSColor.white : .secondaryLabelColor

    title(model, picks.model, color: pickColor)
    title(effort, picks.effort, color: pickColor)
    fast.isHidden = !picks.isFast
    (model.superview as? NSStackView)?.setCustomSpacing(effort.isHidden ? 4 : 0, after: model)

    for control in [mode, model, effort] { control.isEnabled = picks.canPick }
  }

  /// Shows Model and Effort as an accent badge for a moment, after a shortcode changed them.
  func badge() {
    setBadged(true)
    badgeEnd?.cancel()
    badgeEnd = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(1.2))
      guard !Task.isCancelled else { return }

      self?.setBadged(false)
    }
  }

  private func setBadged(_ badged: Bool) {
    let duration = badged ? 0.15 : 0.5

    for popUp in [model, effort] {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = duration
      popUp.wantsLayer = true
      popUp.layer?.add(fade, forKey: "badge")
    }

    isBadged = badged
    showPicks()
    layoutSubtreeIfNeeded()
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      badgeFill.animator().alphaValue = badged ? 1 : 0
    }
  }

  override func viewDidChangeEffectiveAppearance() { needsLayout = true }

  /// The badge spans the visible titles, trimmed of the pull-downs' uneven padding.
  override func layout() {
    super.layout()
    let titles = [model, effort].filter { !$0.isHidden }.map { convert($0.bounds, from: $0) }
    guard let first = titles.first else { return }

    let span = titles.dropFirst().reduce(first) { $0.union($1) }
    badgeFill.frame = NSRect(x: span.minX - 2, y: span.midY - 9, width: span.width - 2, height: 18).integral
    badgeFill.layer?.cornerRadius = 9
    effectiveAppearance.performAsCurrentDrawingAppearance { badgeFill.layer?.backgroundColor = NSColor.controlAccentColor.cgColor }
  }

  private func title(_ popUp: NSPopUpButton, _ title: String?, color: NSColor) {
    popUp.isHidden = title == nil
    popUp.contentTintColor = color
    let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    popUp.itemArray.first?.attributedTitle = NSAttributedString(string: title ?? "", attributes: [.font: font, .foregroundColor: color])
    popUp.synchronizeTitleAndSelectedItem()
    popUp.invalidateIntrinsicContentSize()
  }
}
