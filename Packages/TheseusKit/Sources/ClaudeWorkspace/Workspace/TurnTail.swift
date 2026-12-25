import ClaudeEngine
import Foundation

/// What a conversation's last turn left behind, read from the transcript's tail and kept current by a process run here.
public struct TurnTail: Codable, Equatable, Sendable {
  /// When the wakeup the last turn scheduled fires.
  public var wakeup: Date?
}

extension TurnTail {
  /// A ScheduleWakeup result's `scheduledFor`, milliseconds since 1970 and zero for a call that ended the loop, as the date it names.
  static func wakeup(scheduledFor: Double?) -> Date? {
    guard let scheduledFor, scheduledFor > 0 else { return nil }

    return Date(timeIntervalSince1970: scheduledFor / 1000)
  }

  /// The same facts from a transcript in memory, which a turn's end reads.
  init(_ transcript: Transcript) {
    guard let turn = transcript.turns.last else { return }

    let scheduled = turn.toolCallIds.reversed().lazy.compactMap(transcript.toolCall).first { $0.name == ToolName.scheduleWakeup && $0.output != nil }
    wakeup = Self.wakeup(scheduledFor: scheduled?.output?["scheduledFor"]?.number)
  }
}
