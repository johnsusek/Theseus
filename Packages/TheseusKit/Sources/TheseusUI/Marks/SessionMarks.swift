import AppKit
import TheseusCore

/// The sidebar's colors for a status: orange while waiting, red after a failure, gray while running, blue while unread.
extension StatusMark {
  package var color: NSColor {
    switch self {
    case .waiting: .systemOrange
    case .failed: .systemRed
    case .running: .systemGray
    case .unread: .systemBlue
    }
  }
}

/// How a session's mark looks in the sidebar, History and menus. A task list fills the ring; background agents show how many still run.
extension SessionMark {
  package var mark: Mark {
    let tint = status.color

    switch self {
    case .waiting: return Mark(symbol: "questionmark.circle.fill", tint: tint, label: status.title)
    case .plan: return Mark(symbol: "list.bullet.circle.fill", tint: tint, label: String(localized: .Components.markPlan))
    case .failed: return Mark(symbol: "xmark.circle.fill", tint: tint, label: status.title)
    case .unread: return .dot(tint, label: status.title)
    case .streaming: return Mark(symbol: "ellipsis.circle", tint: tint, motion: .continuous, label: status.title)
    case .tasks(let done, let total): return Mark(symbol: "ellipsis.circle", tint: tint, value: fraction, draws: true, label: String(localized: .Components.markTasksDone(done: done.formatted(), total: total.formatted())))
    case .agents(let done, let total):
      let label = String(localized: .Components.markAgentsFinished(done: done.formatted(), total: total.formatted()))
      guard total - done > 1 else { return Mark(symbol: "ellipsis.circle", tint: tint, motion: .continuous, label: label) }

      // SF Symbols number circles up to 50.
      return Mark(symbol: "\(min(total - done, 50)).circle", tint: tint, label: label)
    }
  }
}

/// How a row shows what its conversation left set to act later.
extension SessionBadge {
  package var mark: Mark {
    switch self {
    case .wakeup(let date): Mark(symbol: "clock", tint: .tertiaryLabelColor, size: 10, label: String(localized: .Components.markWakesAt(time: date.formatted(date: .omitted, time: .shortened))))
    case .watching: Mark(symbol: "eye", tint: .tertiaryLabelColor, size: 10, label: String(localized: .Components.markWatching))
    case .loop(let next): Mark(symbol: "repeat", tint: .tertiaryLabelColor, size: 10, label: next.map { String(localized: .Components.markRepeatsNext(time: $0.formatted(date: .omitted, time: .shortened))) } ?? String(localized: .Components.markRepeats))
    }
  }
}
