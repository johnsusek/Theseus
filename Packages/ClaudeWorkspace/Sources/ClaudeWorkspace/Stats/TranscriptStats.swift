import Foundation

/// Folds a transcript into per-day counters. It keeps only turn-scoped state, so a whole file is refolded whenever it changes.
enum TranscriptStats {
  /// Longer gaps inside a turn are sleep or a lost connection, not work.
  static let gapCap: Double = 30 * 60

  static func days(in file: URL, calendar: Calendar) throws -> [String: DayStats] {
    try days(in: Data(contentsOf: file, options: .alwaysMapped), isAgent: file.deletingLastPathComponent().lastPathComponent == "subagents", calendar: calendar)
  }

  /// Agent transcripts count toward tokens and tool results but not turn time, since the parent's turn stays open while they run.
  static func days(in data: Data, isAgent: Bool, calendar: Calendar) -> [String: DayStats] {
    var days: [String: DayStats] = [:]
    let marksTurns = data.range(of: Data(#""turnPosition":"#.utf8)) != nil
    var countedMessages: Set<String> = []
    var commandKeys: [String: String] = [:]
    var turn: (day: String, seconds: Double)?
    var previous: Date?

    func closeTurn() {
      guard let open = turn else { return }

      days[open.day, default: DayStats()].turnSeconds.append(open.seconds)
      turn = nil
    }

    for line in data.split(separator: 0x0A) {
      guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let date = timestamp(row["timestamp"]) else { continue }

      let day = DayStats.key(date, calendar: calendar)
      let type = row["type"] as? String
      let message = row["message"] as? [String: Any]
      let content = message?["content"] as? [[String: Any]] ?? []

      if type == "assistant", let id = message?["id"] as? String, message?["model"] as? String != "<synthetic>", countedMessages.insert(id).inserted, let usage = message?["usage"] as? [String: Any] {
        days[day, default: DayStats()].inputTokens += usage["input_tokens"] as? Int ?? 0
        days[day, default: DayStats()].cacheReadTokens += usage["cache_read_input_tokens"] as? Int ?? 0
        days[day, default: DayStats()].cacheWriteTokens += usage["cache_creation_input_tokens"] as? Int ?? 0
      }

      if type == "assistant" {
        for block in content where block["type"] as? String == "tool_use" {
          guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }

          let command = (block["input"] as? [String: Any])?["command"] as? String
          commandKeys[id] = name == "Bash" ? command.map(commandKey) ?? name : name
        }
      }

      let results = type == "user" ? content.filter { $0["type"] as? String == "tool_result" } : []
      let decidedByUser = ((row["permissionDecision"] as? [String: Any])?["source"] as? String)?.hasPrefix("user") == true
      // An AskUserQuestion answer also records the user's decision, but it is not a permission prompt.
      let isQuestionAnswer = (row["toolUseResult"] as? [String: Any])?["answers"] != nil

      if !results.isEmpty {
        days[day, default: DayStats()].toolResults += results.count
        days[day, default: DayStats()].toolErrors += results.count { $0["is_error"] as? Bool == true }
      }

      if decidedByUser, !isQuestionAnswer {
        days[day, default: DayStats()].permissionPrompts += 1

        // A call made before the session was resumed sits in another file, so its command is unknown here.
        if let key = (results.first?["tool_use_id"] as? String).flatMap({ commandKeys[$0] }) { days[day, default: DayStats()].askedCommands[key, default: 0] += 1 }
      }

      guard !isAgent else { continue }

      let origin = (row["origin"] as? [String: Any])?["kind"] as? String
      let isTurnLine = row["isMeta"] as? Bool != true && row["isCompactSummary"] as? Bool != true && row["isSidechain"] as? Bool != true

      if isTurnLine, Transcript.opensTurn(type: type, hasTurnPosition: row["turnPosition"] != nil, origin: origin, marksTurns: marksTurns) {
        closeTurn()
        turn = (day, 0)
        previous = date
        continue
      }

      // Time spent waiting on the user's answer is theirs, not the turn's.
      if turn != nil, let last = previous, !decidedByUser, !isQuestionAnswer { turn?.seconds += min(max(date.timeIntervalSince(last), 0), gapCap) }

      previous = date
    }

    closeTurn()
    return days
  }

  /// A Bash command's first two words, after any leading `cd ... &&`.
  static func commandKey(_ command: String) -> String {
    var rest = Substring(command.trimmingCharacters(in: .whitespacesAndNewlines))

    if rest.hasPrefix("cd "), let joint = rest.range(of: "&&") { rest = rest[joint.upperBound...] }

    return rest.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
  }

  private static func timestamp(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }

    return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
  }
}
