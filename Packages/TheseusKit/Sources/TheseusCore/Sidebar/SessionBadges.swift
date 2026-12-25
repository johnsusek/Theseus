import ClaudeWorkspace
import Foundation

/// Something a conversation left set to act later without you, which its row shows after the title.
public enum SessionBadge: Equatable {
  /// A one-off wakeup or scheduled run, at its time.
  case wakeup(Date)
  /// A Monitor watching for a condition.
  case watching
  /// A recurring scheduled job, with its next run while that is still ahead.
  case loop(next: Date?)
}

extension Session {
  /// What the conversation left set to act later: the soonest wakeup, a running monitor and a recurring job. Only while a process
  /// has it open, since each ends with that process; empty for a subagent.
  public func badges(now: Date = .now) -> [SessionBadge] {
    guard agent == nil, state.isOpen else { return [] }

    let jobs = scheduledJobs
    let wakeups = jobs.filter { !$0.recurring }.compactMap(\.next) + [tail.wakeup].compactMap { $0 }
    var badges: [SessionBadge] = []

    if let soonest = wakeups.filter({ $0 > now }).min() { badges.append(.wakeup(soonest)) }

    if backgroundWork[.monitor] != nil { badges.append(.watching) }

    if let loop = jobs.filter(\.recurring).min(by: { ($0.next ?? .distantFuture) < ($1.next ?? .distantFuture) }) {
      badges.append(.loop(next: loop.next.flatMap { $0 > now ? $0 : nil }))
    }

    return badges
  }

  /// The CronCreate jobs no CronDelete has removed, with the first run each result names.
  private var scheduledJobs: [(recurring: Bool, next: Date?)] {
    let calls = transcript.toolCalls.filter { $0.parentToolUseId == nil && ($0.name == ToolName.cronCreate || $0.name == ToolName.cronDelete) && $0.status == .completed }
    let deleted = Set(calls.filter { $0.name == ToolName.cronDelete }.compactMap { $0.input["id"]?.string })

    return calls.filter { $0.name == ToolName.cronCreate }.compactMap { call in
      guard let output = call.output, let id = output["id"]?.string, !deleted.contains(id) else { return nil }

      return (output["recurring"]?.bool == true, output["nextFireAt"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) })
    }
  }
}
