import AppKit
import TheseusCore
import TheseusUI
import Triggers

/// A row of the triggers list: a trigger, or one run under its trigger, which has no link.
enum TriggerListRow: SidebarRow {
  enum ID: Hashable {
    case trigger(String)
    case run(UUID)
  }

  case trigger(TriggerItem)
  case run(TriggerRun)

  var id: ID {
    switch self {
    case .trigger(let item): .trigger(item.path)
    case .run(let run): .run(run.id)
    }
  }

  var linkKind: ItemLink.Kind? {
    guard case .trigger = self else { return nil }

    return .trigger
  }

  var linkKey: String {
    guard case .trigger(let item) = self else { return "" }

    return URL(filePath: item.path).standardizedFileURL.path
  }

  var linkTitle: String {
    guard case .trigger(let item) = self else { return "" }

    return item.name
  }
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
