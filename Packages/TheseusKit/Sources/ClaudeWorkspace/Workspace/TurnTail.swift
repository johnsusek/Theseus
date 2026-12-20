import ClaudeEngine
import Foundation

/// What a conversation's last turn left behind, read from the transcript's tail and kept current by a process run here.
public struct TurnTail: Codable, Equatable, Sendable {
  /// A last turn that did not run to its end.
  public enum Stop: String, Codable, Sendable {
    /// The user interrupted it.
    case interrupted
    /// A request that failed ended it.
    case failed
  }

  public var stop: Stop?
  /// The tokens the newest reply's request held, and the model that answered it.
  public var contextTokens: Int?
  public var model: String?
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

    let wasInterrupted = turn.isInterrupted || transcript.messages[turn.messageRange].contains { message in
      guard case .user(let user) = message.kind else { return false }

      return EnglishMarkers.isInterruption(user.content.text)
    }

    if wasInterrupted {
      stop = .interrupted
    } else if turn.status == .failed {
      stop = .failed
    }

    let reply = transcript.messages.last { message in
      guard case .assistant(let reply) = message.kind else { return false }

      return reply.parentToolUseId == nil && reply.message.model != "<synthetic>" && message.raw["message"]?["usage"] != nil
    }

    if let reply, case .assistant(let body) = reply.kind, let usage = reply.raw["message"]?["usage"] {
      contextTokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].compactMap { usage[$0]?.int }.reduce(0, +)
      model = body.message.model
    }

    let scheduled = turn.toolCallIds.reversed().lazy.compactMap(transcript.toolCall).first { $0.name == "ScheduleWakeup" && $0.output != nil }
    wakeup = Self.wakeup(scheduledFor: scheduled?.output?["scheduledFor"]?.number)
  }
}

/// The context window each model was last seen with, by the model id transcripts record. A transcript does not say how large its
/// model's window was, so the windows come from the context usage that running processes report.
@MainActor
public enum ContextWindows {
  public internal(set) static var tokens = UserDefaults.standard.dictionary(forKey: "ContextWindows") as? [String: Int] ?? [:]

  static func note(_ model: String, tokens window: Int) {
    guard window > 0, tokens[model] != window else { return }

    tokens[model] = window
    UserDefaults.standard.set(tokens, forKey: "ContextWindows")
  }
}
