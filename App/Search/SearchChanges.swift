import CryptoKit
import Foundation

/// A conversation as the index last took it: its conversation item's hash, and each turn's hash and part count.
struct SearchIndexed: Codable, Equatable {
  struct Turn: Codable, Equatable {
    var hash: String
    var parts: Int
  }

  var hash: String
  var turns: [Int: Turn] = [:]

  /// The identifiers of the items the conversation has in the index.
  func identifiers(session: String) -> [String] {
    let turns = self.turns.sorted { $0.key < $1.key }.flatMap { turn, indexed in (0..<indexed.parts).map { SearchTarget.turn(session: session, turn: turn, part: $0).identifier } }
    return [SearchTarget.conversation(session: session).identifier] + turns
  }
}

/// A session or subagent in a transcript, with its turns' text.
struct SearchConversation {
  var session: String
  var title: String
  var turns: [TurnText]
}

/// What an index item holds, before it becomes one.
struct SearchItemText: Equatable {
  var target: SearchTarget
  var title: String
  var prompt: String
  var date: Date?
  /// Nil for a conversation item, which is found by its title alone.
  var text: String?
}

/// What reading a transcript again changes in the index: the items to submit, the identifiers to remove and how the index then holds
/// each conversation. Only turns whose hash changed are submitted, so a finished turn writes its own items and little else.
struct SearchChanges: Equatable {
  var submit: [SearchItemText] = []
  var removing: [String] = []
  var indexed: [String: SearchIndexed] = [:]

  init(previous: [String: SearchIndexed], conversations: [SearchConversation], projectName: String) {
    for conversation in conversations {
      guard let first = conversation.turns.first else { continue }

      let session = conversation.session
      let old = previous[session]
      let head = SearchItemText(target: .conversation(session: session), title: conversation.title, prompt: String(first.prompt.prefix(300)), date: conversation.turns.last?.date, text: nil)
      var indexed = SearchIndexed(hash: Self.hash([head.title, projectName, head.prompt, Self.stamp(head.date)]))

      if indexed.hash != old?.hash { submit.append(head) }

      for turn in conversation.turns {
        let parts = SearchText.parts(turn.text)
        let hash = Self.hash([conversation.title, projectName, turn.prompt, Self.stamp(turn.date), turn.text])
        let kept = old?.turns[turn.turn]
        indexed.turns[turn.turn] = SearchIndexed.Turn(hash: hash, parts: parts.count)
        guard kept?.hash != hash else { continue }

        submit += parts.enumerated().map { part, text in SearchItemText(target: .turn(session: session, turn: turn.turn, part: part), title: conversation.title, prompt: String(turn.prompt.prefix(300)), date: turn.date, text: text) }
        removing += (parts.count..<max(kept?.parts ?? 0, parts.count)).map { SearchTarget.turn(session: session, turn: turn.turn, part: $0).identifier }
      }

      for (turn, kept) in old?.turns ?? [:] where indexed.turns[turn] == nil {
        removing += (0..<kept.parts).map { SearchTarget.turn(session: session, turn: turn, part: $0).identifier }
      }

      self.indexed[session] = indexed
    }

    for (session, old) in previous where indexed[session] == nil { removing += old.identifiers(session: session) }
  }

  private static func stamp(_ date: Date?) -> String { date.map { "\($0.timeIntervalSinceReferenceDate)" } ?? "" }

  /// The first 16 hex characters of the SHA-256 of `fields`.
  private static func hash(_ fields: [String]) -> String {
    SHA256.hash(data: Data(fields.joined(separator: "\u{1}").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }
}
