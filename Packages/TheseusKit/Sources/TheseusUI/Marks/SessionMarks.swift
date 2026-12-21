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

  /// A project's mark for the status, drawn as a session in it would be.
  package var mark: Mark {
    switch self {
    case .waiting: SessionMark.waiting.mark
    case .failed: SessionMark.failed.mark
    case .running: SessionMark.streaming.mark
    case .unread: SessionMark.unread.mark
    }
  }
}

/// How a session's mark looks in the sidebar, History and menus. A working session counts what it waits on in the ring.
extension SessionMark {
  package var mark: Mark {
    let tint = status.color

    switch self {
    case .waiting: return Mark(symbol: "questionmark.circle.fill", tint: tint, label: status.title)
    case .failed: return Mark(symbol: "xmark.circle.fill", tint: tint, label: status.title)
    case .unread: return .dot(tint, label: status.title)
    case .streaming: return Mark(symbol: "ellipsis.circle", tint: tint, motion: .continuous, label: status.title)
    case .tasks(let done, let total): return Mark(symbol: "ellipsis.circle", tint: tint, value: fraction, draws: true, label: String(localized: .Components.markTasksDone(done: done.formatted(), total: total.formatted())))
    case .agents(let done, let total): return Mark(symbol: "person.2.circle", tint: tint, value: fraction, draws: true, label: String(localized: .Components.markAgentsFinished(done: done.formatted(), total: total.formatted())))
    }
  }
}
