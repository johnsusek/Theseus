import AppKit

/// The Activity popover: one row per run the window's `ControlActivity` lists, with the buttons that act on it.
final class ActivityViewController: NSViewController {
  private unowned let controls: WindowControls
  private let stack = NSStackView()
  private var rows: [ActivityRowView] = []
  private var ticker: Timer?

  init(controls: WindowControls) {
    self.controls = controls
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivityViewController is built in code") }

  override func loadView() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 0
    stack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
    stack.widthAnchor.constraint(equalToConstant: 380).isActive = true
    view = stack
    keepCurrent(self) { $0.refresh() }
  }

  /// Uptimes count while the popover is open.
  override func viewWillAppear() {
    super.viewWillAppear()
    ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    ticker?.invalidate()
    ticker = nil
  }

  private func refresh() {
    let entries = controls.activity.entries

    if entries.map(\.control) != rows.map(\.control) {
      rows = entries.map { ActivityRowView(control: $0.control, controls: controls) }

      let separated = rows.enumerated().flatMap { index, row -> [NSView] in
        guard index > 0 else { return [row] }

        let line = NSBox()
        line.boxType = .separator
        return [line, row]
      }

      stack.setViews(separated, in: .top)

      for view in separated { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    for (row, entry) in zip(rows, entries) { row.show(entry.run) }

    preferredContentSize = stack.fittingSize
  }
}

/// One run in the Activity popover: how it is going, its latest output line, and its buttons.
final class ActivityRowView: NSView {
  private enum Action: String {
    case page = "safari", log = "doc.plaintext", restart = "arrow.clockwise", stop = "stop.fill", dismiss = "xmark"
  }

  let control: Control
  private unowned let controls: WindowControls
  private let spinner = NSProgressIndicator()
  private let icon = NSImageView()
  private let time = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let buttons = NSStackView()
  private var actions: [Action] = []

  init(control: Control, controls: WindowControls) {
    self.control = control
    self.controls = controls
    super.init(frame: .zero)
    toolTip = control.help

    let title = NSTextField(labelWithString: control.title)
    let lowest = NSLayoutConstraint.Priority(1)
    title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    time.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    time.setContentHuggingPriority(lowest, for: .horizontal)
    detail.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    detail.textColor = .secondaryLabelColor
    detail.lineBreakMode = .byTruncatingTail
    detail.isSelectable = true
    // A short line must not pull the column narrow, and a long one is cut at the buttons.
    detail.setContentHuggingPriority(lowest, for: .horizontal)
    detail.setContentCompressionResistancePriority(lowest, for: .horizontal)
    spinner.style = .spinning
    spinner.controlSize = .small
    buttons.spacing = 2
    buttons.setHuggingPriority(.required, for: .horizontal)

    let status = NSStackView(views: [spinner, icon])
    let heading = NSStackView(views: [title, time])
    heading.distribution = .fill
    heading.spacing = 6
    heading.alignment = .firstBaseline
    let text = NSStackView(views: [heading, detail])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2

    for view in [status, text, buttons] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      status.widthAnchor.constraint(equalToConstant: 16),
      status.centerYAnchor.constraint(equalTo: centerYAnchor),
      text.leadingAnchor.constraint(equalTo: status.trailingAnchor, constant: 8),
      text.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
      text.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
      heading.widthAnchor.constraint(equalTo: text.widthAnchor),
      detail.widthAnchor.constraint(equalTo: text.widthAnchor),
      buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      buttons.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivityRowView is built in code") }

  func show(_ run: ControlRun) {
    detail.stringValue = run.lastLine ?? ""
    detail.isHidden = run.lastLine == nil

    switch run.state {
    case .running(let since):
      let isServer = control.kind == .toggle
      spinner.isHidden = isServer
      icon.isHidden = !isServer
      isServer ? spinner.stopAnimation(nil) : spinner.startAnimation(nil)
      icon.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: String(localized: .controlRunning))?.withSymbolConfiguration(.init(pointSize: 8, weight: .regular))
      icon.contentTintColor = .systemGreen
      let uptime = Int(Date.now.timeIntervalSince(since))
      // Whole seconds, where `durationText` would count tenths under ten.
      time.stringValue = uptime < 10 ? "\(uptime)s" : durationText(.seconds(uptime))
      time.textColor = .secondaryLabelColor
      show(actions: (control.url == nil ? [] : [.page]) + [.log, .restart, .stop])
    case .finished(let exitCode, let duration):
      let status = ControlStatus(exitCode: exitCode, duration: duration, wasStopped: run.wasStopped, kind: control.kind)
      let (symbol, color, label): (String, NSColor, String) = switch status.tone {
      case .succeeded: ("checkmark.circle.fill", .systemGreen, String(localized: .controlSucceeded))
      case .failed: ("xmark.octagon.fill", .systemRed, String(localized: .controlFailed))
      case .stopped: ("stop.circle", .secondaryLabelColor, String(localized: .controlStopped))
      }

      spinner.isHidden = true
      spinner.stopAnimation(nil)
      icon.isHidden = false
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      icon.contentTintColor = color
      time.stringValue = status.text
      time.textColor = status.tone == .failed ? .systemRed : .secondaryLabelColor
      show(actions: status.tone == .failed ? [.log, .restart, .dismiss] : [.log])
    }
  }

  private func show(actions: [Action]) {
    guard actions != self.actions else { return }

    self.actions = actions
    buttons.setViews(actions.map { action in
      let title = title(of: action)
      let button = NSButton(image: NSImage(systemSymbolName: action.rawValue, accessibilityDescription: title) ?? NSImage(), target: self, action: #selector(act(_:)))
      button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
      button.bezelStyle = .accessoryBarAction
      button.showsBorderOnlyWhileMouseInside = true
      button.controlSize = .small
      button.toolTip = title
      return button
    }, in: .leading)
  }

  private func title(of action: Action) -> String {
    let isRunning = actions.contains(.stop)

    switch action {
    case .page: return String(localized: .controlOpenPage(address: control.address ?? ""))
    case .log: return String(localized: .controlShowLog)
    case .restart: return String(localized: isRunning ? .controlRestart : (control.kind == .toggle ? .controlStartAgain : .controlRunAgain))
    case .stop: return String(localized: .controlStop)
    case .dismiss: return String(localized: .controlDismiss)
    }
  }

  @objc private func act(_ sender: NSButton) {
    guard let action = sender.identifier.flatMap({ Action(rawValue: $0.rawValue) }) else { return }

    switch action {
    case .page:
      controls.closeActivity()
      controls.openPage(control)
    case .log:
      controls.closeActivity()
      controls.showLog(control.id)
    case .restart:
      controls.restart(control)
    case .stop:
      controls.project?.stop(control.id)
    case .dismiss:
      controls.project?.dismiss(control.id)
    }
  }
}
