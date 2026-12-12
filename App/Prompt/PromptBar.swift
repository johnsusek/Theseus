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

/// The row under the prompt's draft: Attach and Permissions at the leading edge; the context ring, Model, Effort, the fast mode bolt,
/// the plan usage gauge and Send or Stop at the trailing edge.
final class PromptBar: NSView, NSMenuDelegate, NSMenuItemValidation {
  static let height = 28.0
  let attach = SymbolButton()
  let send = SymbolButton()
  /// How full the context is. A click opens its popover.
  let meter = SymbolButton()
  /// The plan limits drawn by `planGauge`. A click opens their popover.
  let usage = SymbolButton()
  private let mode = PromptBar.pullDown(.mode, label: .conversationSettingsPermissions)
  private let model = PromptBar.pullDown(.model, label: .menuConversationModel)
  private let effort = PromptBar.pullDown(.effort, label: .menuConversationEffort)
  /// Shows only while fast mode is on, which the Model pull-down turns on and off.
  private let fast = NSImageView()
  /// The items each pull-down lists after its title item.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }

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

  /// Hidden until a session has read the limits, and for an account without any.
  var plan = PlanMeter(nil) {
    didSet { showPlan() }
  }

  private func showPlan() {
    let label = plan.summary ?? String(localized: .promptPlanUsage)
    usage.isHidden = plan.limits.isEmpty
    usage.image = planGauge(plan, label: label, colored: GeneralSettings.shared.usageThresholdColors)
    usage.toolTip = label
      usage.setAccessibilityValue(label)
  }

  init() {
    super.init(frame: .zero)
    let small = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 2, weight: .medium)

    attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: .promptAttach))?.withSymbolConfiguration(small)
    attach.toolTip = String(localized: .promptAttach)
    fast.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: String(localized: .menuConversationFastMode))?.withSymbolConfiguration(small)
    fast.contentTintColor = .controlAccentColor
    fast.toolTip = String(localized: .menuConversationFastMode)

    meter.isHidden = true
    meter.setAccessibilityLabel(String(localized: .promptContext))
    usage.isHidden = true
    usage.setAccessibilityLabel(String(localized: .promptPlanUsage))
    usage.menu = NSMenu()
    usage.menu?.addItem(withTitle: String(localized: .promptThresholdColors), action: #selector(toggleThresholdColors), keyEquivalent: "").target = self
    NotificationCenter.default.addObserver(self, selector: #selector(thresholdColorsChanged), name: .usageThresholdColorsChanged, object: nil)

    for button in [attach, meter, usage, send] {
      button.isBordered = false
      button.controlSize = .small
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
    }

    for popUp in [mode, model, effort] { popUp.menu?.delegate = self }

    // The model's name gives way first when the field is narrow.
    model.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    let leading = NSStackView(views: [attach, mode])
    let trailing = NSStackView(views: [meter, model, effort, fast, usage, send])

    // Spacings even out the visible gaps around the pull-downs' 3.5pt leading and 6pt trailing padding, matching Attach to
    // Permissions, while Model and Effort pull together.
    leading.spacing = 6
    trailing.spacing = 8
    trailing.setCustomSpacing(4, after: effort)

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

  @objc private func toggleThresholdColors() { GeneralSettings.shared.usageThresholdColors.toggle() }

  @objc private func thresholdColorsChanged() { showPlan() }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleThresholdColors) { menuItem.state = GeneralSettings.shared.usageThresholdColors ? .on : .off }
    return true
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
    title(model, picks.model, color: .secondaryLabelColor)
    title(effort, picks.effort, color: .secondaryLabelColor)
    fast.isHidden = !picks.isFast
    (model.superview as? NSStackView)?.setCustomSpacing(effort.isHidden ? 4 : 0, after: model)

    for control in [mode, model, effort] { control.isEnabled = picks.canPick }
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
