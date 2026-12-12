import AppKit
import TheseusUI

/// What the prompt's row shows of the conversation's picks. A nil title hides its pull-down.
struct PromptPicks: Equatable {
  var mode: String?
  var isBypass = false
  var model: String?
  var effort: String?
  var isFast = false
  var canPick = false
}

/// The row under the prompt's draft: Attach, Model, Effort, the fast mode bolt and Permissions at the leading edge; the context
/// ring, the plan usage gauge and Send or Stop at the trailing edge.
final class PromptBar: NSView, NSMenuDelegate, NSMenuItemValidation {
  static let height = 32.0
  let attach = PromptCircleButton(restFill: 0)
  let send = PromptCircleButton(restFill: 0.1)
  /// How full the context is. A click opens its popover.
  let meter = SymbolButton()
  /// The plan limits drawn by `planGauge`. A click opens their popover.
  let usage = SymbolButton()
  private let mode = PromptBar.pullDown(.mode, label: .conversationSettingsPermissions)
  private let model = PromptBar.pullDown(.model, label: .menuConversationModel)
  private let effort = PromptBar.pullDown(.effort, label: .menuConversationEffort)
  private let transcript = PromptBar.pullDown(.transcript, label: .menuViewTranscript)
  /// Shows only while fast mode is on, which the Model pull-down turns on and off.
  private let fast = NSImageView()
  /// The items each pull-down lists after its title item.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }

  /// While a turn runs the pickers' titles fade.
  var isBusy = false {
    didSet { if isBusy != oldValue { showPicks() } }
  }

  /// Nil hides the pickers and the bolt: another app has the session open.
  var picks: PromptPicks? {
    didSet { if picks != oldValue { showPicks() } }
  }

  /// Whether this conversation has a transcript level of its own, which tints the Transcript pull-down.
  var picksTranscript = false {
    didSet { transcript.contentTintColor = picksTranscript ? .controlAccentColor : .secondaryLabelColor }
  }

  /// Hidden until the session has reported its context.
  var context = ContextMeter() {
    didSet {
      guard context != oldValue else { return }

      let tooltip = context.tooltip()
      meter.isHidden = context.max == 0
      meter.image = usageRing(context.fraction, side: PromptCircleButton.diameter, color: .secondaryLabelColor, label: tooltip)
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
    usage.image = planGauge(plan, side: PromptCircleButton.diameter, label: label, colored: GeneralSettings.shared.usageThresholdColors)
    usage.toolTip = label
      usage.setAccessibilityValue(label)
  }

  init() {
    super.init(frame: .zero)
    let small = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 2, weight: .medium)

    attach.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: String(localized: .promptAttach))?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    attach.contentTintColor = .labelColor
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

    for button in [meter, usage] {
      button.isBordered = false
      button.controlSize = .small
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
    }

    for popUp in [mode, model, effort, transcript] { popUp.menu?.delegate = self }

    transcript.itemArray.first?.image = NSImage(systemSymbolName: "text.line.3.summary", accessibilityDescription: String(localized: .menuViewTranscript))?.withSymbolConfiguration(small)
    (transcript.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
    transcript.imagePosition = .imageOnly
    transcript.contentTintColor = .secondaryLabelColor

    // The model's name gives way first when the field is narrow.
    model.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    let leading = NSStackView(views: [attach, model, effort, fast, mode])
    let trailing = NSStackView(views: [transcript, meter, usage, send])

    leading.spacing = 6
    trailing.spacing = 8

    for stack in [leading, trailing] {
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
    }

    NSLayoutConstraint.activate([
      leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      leading.centerYAnchor.constraint(equalTo: centerYAnchor),
      trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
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
    guard let popUp = [mode, model, effort, transcript].first(where: { $0.menu === menu }), let kind = SessionMenu(rawValue: popUp.tag), let title = menu.items.first else { return }

    menu.items = [title] + menuItems(kind)
  }

  /// Only the main window's Bypass has color.
  func windowActiveChanged() { showPicks() }

  /// Send while there is a draft to send, Stop while a turn runs and the draft is empty.
  func showSend(stops: Bool, canSend: Bool) {
    let label = String(localized: stops ? .promptStop : .promptSend)
    let symbol = NSImage.SymbolConfiguration(pointSize: stops ? 11 : 14, weight: .medium)
    send.image = NSImage(systemSymbolName: stops ? "stop.fill" : "arrow.up", accessibilityDescription: label)?.withSymbolConfiguration(symbol)
    send.isEnabled = stops || canSend
    send.contentTintColor = send.isEnabled ? .labelColor : .tertiaryLabelColor
    send.toolTip = label
  }

  private func showPicks() {
    let picks = picks ?? PromptPicks()
    let color = picks.isBypass && window?.isMainWindow == true ? NSColor.systemRed : .secondaryLabelColor

    title(mode, picks.mode, color: color)
    title(model, picks.model, color: .secondaryLabelColor)
    title(effort, picks.effort, color: .secondaryLabelColor)
    fast.isHidden = !picks.isFast

    for control in [mode, model, effort] { control.isEnabled = picks.canPick }
  }

  /// While a turn runs the titles fade; the pull-downs still open.
  private func title(_ popUp: NSPopUpButton, _ title: String?, color: NSColor) {
    let color = isBusy ? color.withAlphaComponent(0.5) : color
    popUp.isHidden = title == nil
    popUp.contentTintColor = color
    popUp.itemArray.first?.attributedTitle = NSAttributedString(string: title ?? "", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color])
    popUp.synchronizeTitleAndSelectedItem()
    popUp.invalidateIntrinsicContentSize()
  }
}
