import AppKit
import TheseusCore
import TheseusUI

/// What the prompt's row shows of the conversation's picks. A nil title hides its pull-down.
struct PromptPicks: Equatable {
  var mode: String?
  var isBypass = false
  var model: String?
  var effort: String?
  var isFast = false
  /// Fable tints the Model pull-down yellow.
  var isFable = false
  /// The CLI's words on its switch to another model, which mark the Model pull-down while the switch holds.
  var fallback: String?
  var canPick = false
  /// A started custom-model conversation keeps its model.
  var locksModel = false
  /// A custom model's turns are not Claude plan usage.
  var hidesPlan = false
}

/// The row under the prompt's draft: Attach, Worktree, Model, Effort, the fast mode bolt and Permissions at the leading edge; the context
/// ring, the plan usage gauge and Send or Stop at the trailing edge.
final class PromptBar: NSView, NSMenuDelegate, NSMenuItemValidation {
  static let height = 32.0
  /// The round buttons' diameter, which the meter images fill.
  static let side = 28.0
  let attach = PromptBar.circleButton()
  /// Starts a new conversation in a git worktree of its own. Pressed in while on.
  let worktree = PromptBar.circleButton()
  let send = PromptBar.circleButton(.glass)
  /// Shows while the draft holds an earlier prompt to send again, and puts the conversation back as it was.
  let cancelEdit = NSButton(title: String(localized: .promptCancelEdit), target: nil, action: #selector(ConversationController.cancelEdit(_:)))
  /// How full the context is. A click opens its popover.
  let meter = PromptBar.circleButton()
  /// The plan limits drawn by `planGauge`. A click opens their popover.
  let usage = PromptBar.circleButton()
  private let mode = PromptBar.pullDown(.mode, label: .conversationSettingsPermissions)
  private let model = PromptBar.pullDown(.model, label: .menuConversationModel)
  private let effort = PromptBar.pullDown(.effort, label: .menuConversationEffort)
  private let transcript = PromptBar.pullDown(.transcript, label: .menuViewTranscript, popUp: PromptBar.circle(NSPopUpButton(frame: .zero, pullsDown: true)))
  /// Shows only while fast mode is on, which the Model pull-down turns on and off.
  private let fast = NSImageView()
  /// The items each pull-down lists after its title item.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }
  var modelMenuOpened: (NSMenu) -> Void = { _ in }

  /// Nil hides the pickers and the bolt: another app has the session open.
  var picks: PromptPicks? {
    didSet {
      guard picks != oldValue else { return }

      if let was = oldValue?.model, let now = picks?.model, was != now { pulsing.insert(model) }

      if let was = oldValue?.effort, let now = picks?.effort, was != now { pulsing.insert(effort) }

      showPicks()
      endPulse()
    }
  }

  /// Pull-downs whose title just changed, drawn in the accent color for a moment.
  private var pulsing: Set<NSPopUpButton> = []
  private var pulseEnd: Task<Void, Never>?

  /// Whether this conversation has a transcript level of its own, which tints the Transcript pull-down.
  var picksTranscript = false {
    didSet { transcript.contentTintColor = picksTranscript ? .controlAccentColor : .secondaryLabelColor }
  }

  /// Nil hides the worktree toggle: only a new conversation in a git repository can start in a worktree.
  var usesWorktree: Bool? {
    didSet {
      worktree.isHidden = usesWorktree == nil
      worktree.state = usesWorktree == true ? .on : .off
    }
  }

  /// Hidden until the session has reported its context.
  var context = ContextMeter() {
    didSet {
      guard context != oldValue else { return }

      let tooltip = context.tooltip()
      meter.isHidden = context.max == 0
      meter.image = Mark(symbol: "circle", value: context.fraction, draws: true, size: 17, label: tooltip).image
      meter.toolTip = tooltip
      meter.setAccessibilityValue(tooltip)
    }
  }

  /// Hidden until a session has read the limits, and for an account without any.
  var plan = PlanMeter(nil, balance: nil) {
    didSet { showPlan() }
  }

  private var hidesUsage: Bool { plan.limits.isEmpty || picks?.hidesPlan == true }

  private func showPlan() {
    let label = plan.summary ?? String(localized: .promptPlanUsage)
    usage.isHidden = hidesUsage
    usage.image = planGauge(plan, side: Self.side, label: label, colored: GeneralSettings.shared.usageThresholdColors)
    usage.toolTip = label
    usage.setAccessibilityValue(label)
  }

  init() {
    super.init(frame: .zero)
    let small = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 2, weight: .medium)

    attach.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: String(localized: .promptAttach))?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    attach.toolTip = String(localized: .promptAttach)
    worktree.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: String(localized: .promptWorktree))?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    worktree.toolTip = String(localized: .promptWorktree)
    worktree.setButtonType(.pushOnPushOff)
    worktree.isHidden = true
    fast.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: String(localized: .menuConversationFastMode))?.withSymbolConfiguration(small)
    fast.contentTintColor = .controlAccentColor
    fast.toolTip = String(localized: .menuConversationFastMode)

    meter.isHidden = true
    meter.setAccessibilityLabel(String(localized: .promptContext))
    usage.isHidden = true
    usage.setAccessibilityLabel(String(localized: .promptPlanUsage))
    usage.menu = NSMenu()
    usage.menu?.addItem(withTitle: String(localized: .promptThresholdColors), action: #selector(toggleThresholdColors), keyEquivalent: "").target = self
    keepCurrent(self) { $0.showPlan() }

    for popUp in [mode, model, effort, transcript] { popUp.menu?.delegate = self }

    transcript.itemArray.first?.image = NSImage(systemSymbolName: "text.line.3.summary", accessibilityDescription: String(localized: .menuViewTranscript))?.withSymbolConfiguration(small)
    (transcript.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
    transcript.isBordered = true
    transcript.bezelStyle = .accessoryBarAction
    transcript.showsBorderOnlyWhileMouseInside = true
    transcript.borderShape = .circle
    transcript.imagePosition = .imageOnly
    transcript.contentTintColor = .secondaryLabelColor

    cancelEdit.bezelStyle = .accessoryBarAction
    cancelEdit.isHidden = true

    // The model's name gives way first when the field is narrow.
    model.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    let leading = NSStackView(views: [attach, worktree, model, effort, fast, mode])
    let trailing = NSStackView(views: [transcript, meter, usage, cancelEdit, send])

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

  /// A round symbol button whose accessory bar bezel shows on hover; a `.glass` one shows its circle at rest.
  private static func circleButton(_ bezel: NSButton.BezelStyle = .accessoryBarAction) -> NSButton {
    let button = SymbolButton()
    button.bezelStyle = bezel
    button.showsBorderOnlyWhileMouseInside = bezel == .accessoryBarAction
    button.borderShape = .circle
    return circle(button)
  }

  private static func circle<Button: NSButton>(_ button: Button) -> Button {
    button.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: side), button.heightAnchor.constraint(equalToConstant: side)])
    return button
  }

  /// A borderless pull-down whose title is its menu's first item.
  private static func pullDown(_ kind: SessionMenu, label: LocalizedStringResource, popUp: NSPopUpButton = NSPopUpButton(frame: .zero, pullsDown: true)) -> NSPopUpButton {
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

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleThresholdColors) { menuItem.state = GeneralSettings.shared.usageThresholdColors ? .on : .off }
    return true
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let popUp = [mode, model, effort, transcript].first(where: { $0.menu === menu }), let kind = SessionMenu(rawValue: popUp.tag), let title = menu.items.first else { return }

    menu.items = [title] + menuItems(kind)
  }

  func menuWillOpen(_ menu: NSMenu) {
    guard model.menu === menu else { return }

    modelMenuOpened(menu)
  }

  func menuDidClose(_ menu: NSMenu) { CustomModelMenu.closed(menu) }

  /// The pull-downs' items have no shortcuts, so a key press need not rebuild them.
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }

  /// Send while there is a draft to send, Stop while a turn runs and the draft is empty.
  func showSend(stops: Bool, canSend: Bool) {
    let label = String(localized: stops ? .promptStop : .promptSend)
    let symbol = NSImage.SymbolConfiguration(pointSize: stops ? 11 : 14, weight: .medium)
    send.image = NSImage(systemSymbolName: stops ? "stop.fill" : "arrow.up", accessibilityDescription: label)?.withSymbolConfiguration(symbol)
    send.isEnabled = stops || canSend
    send.toolTip = stops ? withShortcut(label, #selector(ConversationController.stopSession(_:))) : label
  }

  private func endPulse() {
    guard !pulsing.isEmpty else { return }

    pulseEnd?.cancel()
    pulseEnd = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(450))
      } catch {
        return
      }

      guard let self, !Task.isCancelled else { return }

      let fade = CATransition()
      fade.duration = 0.35

      for popUp in pulsing {
        popUp.wantsLayer = true
        popUp.layer?.add(fade, forKey: "pulse")
      }

      pulsing = []
      showPicks()
    }
  }

  private func showPicks() {
    let picks = picks ?? PromptPicks()
    let label = NSColor.secondaryLabelColor
    let color = picks.isBypass ? NSColor.systemRed : label

    title(mode, picks.mode, color: color)
    var modelColor = picks.isFable ? NSColor.systemYellow : label

    if picks.fallback != nil { modelColor = .systemOrange }

    if pulsing.contains(model) { modelColor = .controlAccentColor }

    let warning = String(localized: .promptModelSwitched)
    model.itemArray.first?.image = picks.fallback == nil ? nil : NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: warning)?.withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .medium))
    model.toolTip = picks.fallback ?? String(localized: .menuConversationModel)
    title(model, picks.model, color: modelColor)
    title(effort, picks.effort, color: pulsing.contains(effort) ? .controlAccentColor : label)
    fast.isHidden = !picks.isFast
    usage.isHidden = hidesUsage
    mode.isEnabled = picks.canPick
    model.isEnabled = picks.canPick && !picks.locksModel
    effort.isEnabled = picks.canPick
  }

  private func title(_ popUp: NSPopUpButton, _ title: String?, color: NSColor) {
    popUp.isHidden = title == nil
    popUp.contentTintColor = color
    popUp.itemArray.first?.attributedTitle = NSAttributedString(string: title ?? "", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color])
    popUp.synchronizeTitleAndSelectedItem()
    popUp.invalidateIntrinsicContentSize()
  }
}
