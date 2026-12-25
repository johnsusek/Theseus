import AppKit
import Observation
import TheseusCore
import TheseusStorage
import TheseusUI

/// What the prompt's row shows of the conversation's picks. A nil title hides its pull-down.
struct PromptPicks: Equatable {
  var mode: String?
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
/// gauge, the plan usage gauge and Send or Stop at the trailing edge.
final class PromptBar: NSView, NSMenuDelegate {
  static let height = 32.0
  /// The round buttons' diameter, which the meter images fill.
  static let side = 28.0
  let attach = PromptBar.circleButton()
  /// Starts a new conversation in a git worktree of its own. Pressed in while on.
  let worktree = PromptBar.circleButton()
  let send = PromptBar.circleButton(.glass)
  /// Shows while the draft holds an earlier prompt to send again, and puts the conversation back as it was.
  let cancelEdit = NSButton(title: String(localized: .promptCancelEdit), target: nil, action: #selector(ConversationController.cancelEdit(_:)))
  /// How full the context is, drawn by `contextGauge`. A click opens its popover.
  let meter = PromptBar.circleButton()
  /// The plan limits drawn by `planGauge`. A click opens their popover.
  let usage = PromptBar.circleButton()
  private let mode = PromptBar.pullDown(.mode, label: .conversationSettingsPermissions)
  private let model = PromptBar.pullDown(.model, label: .menuConversationModel)
  private let effort = PromptBar.pullDown(.effort, label: .menuConversationEffort)
  private let transcript = PromptBar.pullDown(.transcript, label: .menuViewTranscript, popUp: PromptBar.circle(RowPullDown(frame: .zero, pullsDown: true)))
  private let lensPicker = PromptBar.pullDown(.lens, label: .promptLens, popUp: PromptBar.circle(RowPullDown(frame: .zero, pullsDown: true)))
  /// Shows only while fast mode is on, which the Model pull-down turns on and off.
  private let fast = NSImageView()
  private let leading = NSStackView()
  private let trailing = NSStackView()
  /// The controls the row's context menu can hide, in row order: a settings key, the control and its menu title.
  private lazy var hideable: [(key: String, view: NSView, title: String)] = [
    ("attach", attach, String(localized: .promptAttach)),
    ("worktree", worktree, String(localized: .promptWorktree)),
    ("model", model, String(localized: .menuConversationModel)),
    ("effort", effort, String(localized: .menuConversationEffort)),
    ("fast", fast, String(localized: .menuConversationFastMode)),
    ("mode", mode, String(localized: .conversationSettingsPermissions)),
    ("lens", lensPicker, String(localized: .promptLens)),
    ("transcript", transcript, String(localized: .menuViewTranscript)),
    ("context", meter, String(localized: .promptContext)),
    ("usage", usage, String(localized: .promptPlanUsage)),
    ("send", send, String(localized: .promptSend))
  ]
  /// Controls the conversation's state hides, such as the bolt while fast mode is off; the context menu leaves them out.
  private var unavailable: Set<NSView> = []
  /// The items each pull-down lists after its title item.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }
  var modelMenuOpened: () -> Void = {}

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

  /// The lens the transcript shows, whose symbol the Lens pull-down draws, tinted while it is not the whole transcript.
  var lens = TranscriptLens.transcript {
    didSet { showLens() }
  }

  private func showLens() {
    let small = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 2, weight: .medium)
    lensPicker.itemArray.first?.image = NSImage(systemSymbolName: lens.symbolName, accessibilityDescription: lens.title)?.withSymbolConfiguration(small)
    lensPicker.contentTintColor = lens == .transcript ? .secondaryLabelColor : .controlAccentColor
    lensPicker.setAccessibilityValue(lens.title)
  }

  /// Nil hides the worktree toggle: only a new conversation in a git repository can start in a worktree.
  var usesWorktree: Bool? {
    didSet {
      show(worktree, usesWorktree != nil)
      worktree.state = usesWorktree == true ? .on : .off
    }
  }

  /// Hidden until the session has reported its context.
  var context = ContextMeter() {
    didSet {
      guard context != oldValue else { return }

      let tooltip = context.tooltip()
      show(meter, context.max != 0)
      meter.image = contextGauge(context, side: Self.side, label: tooltip)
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
    show(usage, !hidesUsage)
    usage.image = planGauge(plan, side: Self.side, label: label)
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
    fast.image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: String(localized: .menuConversationFastMode))?.withSymbolConfiguration(small)
    fast.contentTintColor = .controlAccentColor
    fast.toolTip = String(localized: .menuConversationFastMode)
    effort.toolTip = withShortcut(String(localized: .menuConversationEffort), #selector(ConversationController.pickNextEffort(_:)))
    transcript.toolTip = withShortcut(String(localized: .menuViewTranscript), #selector(ConversationController.pickNextTranscriptLevel(_:)))

    meter.setAccessibilityLabel(String(localized: .promptContext))
    usage.setAccessibilityLabel(String(localized: .promptPlanUsage))

    for popUp in [mode, model, effort, transcript, lensPicker] { popUp.menu?.delegate = self }

    transcript.itemArray.first?.image = NSImage(systemSymbolName: "text.line.3.summary", accessibilityDescription: String(localized: .menuViewTranscript))?.withSymbolConfiguration(small)

    for popUp in [transcript, lensPicker] {
      (popUp.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      popUp.isBordered = true
      popUp.bezelStyle = .accessoryBarAction
      popUp.showsBorderOnlyWhileMouseInside = true
      popUp.borderShape = .circle
      popUp.imagePosition = .imageOnly
    }

    transcript.contentTintColor = .secondaryLabelColor
    // View > Lens > Show Diffs lives on the window controller, which ConversationKit cannot name.
    lensPicker.toolTip = withShortcut(String(localized: .promptLens), Selector(("toggleLens:")))
    showLens()

    cancelEdit.bezelStyle = .accessoryBarAction
    cancelEdit.isHidden = true

    // The model's name gives way first when the field is narrow.
    model.setContentCompressionResistancePriority(.init(1), for: .horizontal)

    for view in [attach, worktree, model, effort, fast, mode] { leading.addArrangedSubview(view) }

    for view in [lensPicker, transcript, meter, usage, cancelEdit, send] { trailing.addArrangedSubview(view) }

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

    unavailable = [worktree, meter, usage]
    showPicks()
    keepCurrent(self) { $0.showHidden() }
  }

  /// A stack's visibility priority would hide a control by setting its `isHidden`, and clear it on showing it again, so the row keeps
  /// the state's part in `unavailable` and sets `isHidden` from both.
  private func showHidden() {
    let hidden = HiddenControls.shared.keys

    for (key, view, _) in hideable { view.isHidden = unavailable.contains(view) || hidden.contains(key) }
  }

  private func show(_ view: NSView, _ shows: Bool) {
    if shows { unavailable.remove(view) } else { unavailable.insert(view) }

    let key = hideable.first { $0.view === view }?.key ?? ""
    view.isHidden = !shows || HiddenControls.shared.keys.contains(key)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    let hidden = HiddenControls.shared.keys

    for (key, view, title) in hideable where !unavailable.contains(view) {
      let item = menu.addItem(withTitle: title, action: #selector(toggleControl(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = key
      item.state = hidden.contains(key) ? .off : .on
    }

    return menu
  }

  @objc private func toggleControl(_ sender: NSMenuItem) {
    guard let key = sender.representedObject as? String else { return }

    if HiddenControls.shared.keys.remove(key) == nil { HiddenControls.shared.keys.insert(key) }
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
  private static func pullDown(_ kind: SessionMenu, label: LocalizedStringResource, popUp: NSPopUpButton = RowPullDown(frame: .zero, pullsDown: true)) -> NSPopUpButton {
    popUp.isBordered = false
    popUp.tag = kind.rawValue
    popUp.addItem(withTitle: "")
    popUp.setAccessibilityLabel(String(localized: label))
    popUp.toolTip = String(localized: label)
    (popUp.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
    (popUp.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
    return popUp
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let popUp = [mode, model, effort, transcript, lensPicker].first(where: { $0.menu === menu }), let kind = SessionMenu(rawValue: popUp.tag), let title = menu.items.first else { return }

    menu.items = [title] + menuItems(kind)
  }

  func menuWillOpen(_ menu: NSMenu) {
    guard model.menu === menu else { return }

    modelMenuOpened()
  }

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

    title(mode, picks.mode, color: label)
    var modelColor = picks.isFable ? NSColor.systemYellow : label

    if picks.fallback != nil { modelColor = .systemOrange }

    if pulsing.contains(model) { modelColor = .controlAccentColor }

    let warning = String(localized: .promptModelSwitched)
    model.itemArray.first?.image = picks.fallback == nil ? nil : NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: warning)?.withSymbolConfiguration(.init(pointSize: NSFont.smallSystemFontSize, weight: .medium))
    model.toolTip = picks.fallback ?? String(localized: .menuConversationModel)
    title(model, picks.model, color: modelColor)
    title(effort, picks.effort, color: pulsing.contains(effort) ? .controlAccentColor : label)
    show(fast, picks.isFast)
    show(usage, !hidesUsage)
    mode.isEnabled = picks.canPick
    model.isEnabled = picks.canPick && !picks.locksModel
    effort.isEnabled = picks.canPick
  }

  private func title(_ popUp: NSPopUpButton, _ title: String?, color: NSColor) {
    show(popUp, title != nil)
    popUp.contentTintColor = color
    popUp.itemArray.first?.attributedTitle = NSAttributedString(string: title ?? "", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color])
    popUp.synchronizeTitleAndSelectedItem()
    popUp.invalidateIntrinsicContentSize()
  }
}

/// A pull-down whose right-click opens the row's context menu: a pop-up button's `menu` is its pull-down, which a right-click would open.
private final class RowPullDown: NSPopUpButton {
  override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// The prompt row's controls hidden from its context menu, by `PromptBar` key, the same in every window.
@MainActor @Observable
private final class HiddenControls {
  static let shared = HiddenControls()

  var keys = Set(AppSettings.shared.read(.promptHiddenControls) as [String]? ?? []) {
    didSet { AppSettings.shared.write(keys.sorted(), .promptHiddenControls) }
  }
}
