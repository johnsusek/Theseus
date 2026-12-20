import AppKit
import Triggers

/// A trigger's sidebar row. One object per file, so the outline sees the same item across reloads.
final class TriggerRow {
  var item: TriggerItem

  init(_ item: TriggerItem) { self.item = item }
}

/// One run under its trigger's row.
final class TriggerRunRow {
  var run: TriggerRun

  init(_ run: TriggerRun) { self.run = run }
}

/// What a trigger row says under its name: a problem, its approval, or when it next runs.
@MainActor
func triggerStateText(_ item: TriggerItem, agentOn: Bool, now: Date = .now) -> String {
  if let error = item.registryError { return error }

  if let error = item.runLogError { return error }

  if item.runs.first?.outcome == .running { return TriggerRun.Outcome.running.title }

  switch item.state {
  case .problem(let problem): return problem.localizedDescription
  case .unapproved: return String(localized: .triggerStateUnapproved)
  case .edited: return String(localized: .triggerStateEdited)
  case .paused: return String(localized: .triggerStatePaused)
  case .pausedAll: return String(localized: .triggerStatePausedAll)
  case .approved: break
  }

  guard agentOn else { return String(localized: .triggerStateAgentOff) }

  switch item.file?.event {
  case .schedule:
    guard let next = item.next else { return String(localized: .triggerStateDone) }

    return String(localized: .triggerStateNext(time: next.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))))
  case .file(let target): return String(localized: .triggerStateWatching(name: target.lastPathComponent))
  case .manual, .attachments, nil: return String(localized: .triggerStateManual)
  }
}

extension TriggerItem {
  /// A symbol for the event, in the accent color while the trigger is armed. An armed schedule's clock fills its ring as its next
  /// run nears.
  @MainActor
  func mark(agentOn: Bool) -> Mark {
    let isArmed = registryError == nil && state == .approved && agentOn
    var mark = Mark(symbol: "bolt", tint: isArmed ? .controlAccentColor : .tertiaryLabelColor)

    switch file?.event {
    case .schedule: mark.symbol = "clock"
    case .file: mark.symbol = "folder"
    case .manual, .attachments, nil: break
    }

    // An armed schedule's clock fills its ring as its next run nears.
    guard isArmed, let next, let since, next > since else { return mark }

    mark.symbol = "clock.circle"
    mark.draws = true
    mark.value = min(max(Date.now.timeIntervalSince(since) / next.timeIntervalSince(since), 0), 1)
    return mark
  }
}

/// A trigger's row: a symbol for its event, its name, and its state on a second line.
final class TriggerCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("TriggerCell")
  private let symbol = MarkView()
  private let name = NSTextField(labelWithString: "")
  private let state = NSTextField(labelWithString: "")
  let bookmark = BookmarkBadge()

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    state.textColor = .secondaryLabelColor

    for label in [name, state] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    let text = NSStackView(views: [name, state])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    let row = NSStackView(views: [symbol, text])
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
    bookmark.place(in: self, after: row, before: trailingAnchor, inset: 6)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TriggerCell is built in code") }

  func show(_ item: TriggerItem, agentOn: Bool) {
    symbol.show(item.mark(agentOn: agentOn))
    name.stringValue = item.name
    state.stringValue = triggerStateText(item, agentOn: agentOn)
    toolTip = item.registryError ?? item.path
  }
}

/// A run's row: its outcome and when it started, with the model's last reply as the tooltip.
final class TriggerRunCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("TriggerRunCell")
  private let label = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    label.lineBreakMode = .byTruncatingTail
    label.translatesAutoresizingMaskIntoConstraints = false
    textField = label
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TriggerRunCell is built in code") }

  func show(_ run: TriggerRun) {
    let time = run.started.formatted(date: .abbreviated, time: .shortened)
    label.stringValue = String(localized: .triggerRunRow(outcome: run.outcome.title, time: time))
    label.textColor = run.outcome == .failed || run.outcome == .blocked ? .systemRed : run.session == nil ? .secondaryLabelColor : .labelColor
    toolTip = run.summary
  }
}
