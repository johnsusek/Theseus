import Foundation

/// Folds a transcript into per-day counters. It keeps only turn-scoped state, so a whole file is refolded whenever it changes.
enum TranscriptStats {
  /// Longer gaps inside a turn are sleep or a lost connection, not work.
  static let gapCap: Double = 30 * 60

  struct Fold: Sendable {
    var days: [String: DayStats] = [:]
    /// The first working directory a row records, which files the transcript under its project.
    var workingDirectory: String?
  }

  private struct OpenTurn {
    var day: String
    var seconds: Double = 0
    var broken = false
  }

  static func fold(_ file: URL, calendar: Calendar) throws -> Fold {
    fold(try Data(contentsOf: file, options: .alwaysMapped), isAgent: file.deletingLastPathComponent().lastPathComponent == "subagents", calendar: calendar)
  }

  /// Agent transcripts count toward tokens and tools but not turns, time, prompts or sessions, since the parent's turn stays open while they run.
  static func fold(_ data: Data, isAgent: Bool, calendar: Calendar) -> Fold {
    var fold = Fold()
    let marksTurns = data.range(of: Data(#""turnPosition":"#.utf8)) != nil
    var countedMessages: Set<String> = []
    var calls: [String: (name: String, command: String?)] = [:]
    var turn: OpenTurn?
    var previous: Date?
    var firstDay: String?
    var entrypoint: String?

    func closeTurn() {
      guard let open = turn else { return }

      fold.days[open.day, default: DayStats()].turnSeconds.append(open.seconds)

      if !open.broken { fold.days[open.day, default: DayStats()].longestRunSeconds = max(fold.days[open.day]?.longestRunSeconds ?? 0, open.seconds) }

      turn = nil
    }

    for line in data.split(separator: 0x0A) {
      guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let date = timestamp(row["timestamp"]) else { continue }

      let day = DayStats.key(date, calendar: calendar)
      let type = row["type"] as? String
      let message = row["message"] as? [String: Any]
      let content = message?["content"] as? [[String: Any]] ?? []

      func count(_ change: (inout DayStats) -> Void) { change(&fold.days[day, default: DayStats()]) }

      if fold.workingDirectory == nil, let cwd = row["cwd"] as? String { fold.workingDirectory = cwd }

      if firstDay == nil { firstDay = day }

      if entrypoint == nil { entrypoint = row["entrypoint"] as? String }

      if type == "system", row["subtype"] as? String == "compact_boundary" { count { $0.compactions += 1 } }

      if type == "assistant", row["isApiErrorMessage"] as? Bool == true { count { $0.apiErrors += 1 } }

      if type == "assistant", let id = message?["id"] as? String, let model = message?["model"] as? String, model != "<synthetic>", countedMessages.insert(id).inserted, let usage = message?["usage"] as? [String: Any] {
        let speed = usage["speed"] as? String
        count { day in
          day.tokens[model, default: DayStats.Tokens()].add(DayStats.Tokens(
            replies: 1,
            input: usage["input_tokens"] as? Int ?? 0,
            output: usage["output_tokens"] as? Int ?? 0,
            cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0,
            cacheWrite: usage["cache_creation_input_tokens"] as? Int ?? 0,
            thinking: (usage["output_tokens_details"] as? [String: Any])?["thinking_tokens"] as? Int ?? 0
          ))

          if let effort = row["effort"] as? String { day.efforts[effort, default: 0] += 1 }

          if speed != nil { day.timedReplies += 1 }

          if speed == "fast" { day.fastReplies += 1 }
        }
      }

      if type == "assistant" {
        for block in content where block["type"] as? String == "tool_use" {
          guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }

          let input = block["input"] as? [String: Any]
          calls[id] = (name, input?["command"] as? String)
          count { day in
            day.tools[name, default: DayStats.ToolCounts()].calls += 1

            if name == "Skill" { day.skills[input?["skill"] as? String ?? "", default: 0] += 1 }

            if name == "Agent" || name == "Task" { day.agentTypes[input?["subagent_type"] as? String ?? "", default: 0] += 1 }
          }
        }
      }

      let decision = row["permissionDecision"] as? [String: Any]
      let decidedByUser = (decision?["source"] as? String)?.hasPrefix("user") == true
      let toolResult = row["toolUseResult"] as? [String: Any]
      // An AskUserQuestion answer also records the user's decision, but it is not a permission prompt.
      let isQuestionAnswer = toolResult?["answers"] != nil

      if type == "user" {
        let results = content.filter { $0["type"] as? String == "tool_result" }
        let texts = (message?["content"] as? String).map { [$0] } ?? content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }

        if texts.contains(where: { $0.hasPrefix("[Request interrupted by user") }) { count { $0.interruptions += 1 } }

        if decision?["decision"] as? String == "reject", decision?["source"] as? String == "user_reject" { count { $0.rejections += 1 } }

        for result in results {
          let call = (result["tool_use_id"] as? String).flatMap { calls[$0] }
          let failed = result["is_error"] as? Bool == true

          count { day in
            day.toolResults += 1

            if failed { day.toolErrors += 1 }

            if let call, failed { day.tools[call.name, default: DayStats.ToolCounts()].failures += 1 }

            if let call, !failed, call.name == "Bash", let command = call.command {
              if command.contains(commitPattern) { day.commits += 1 }

              if command.contains(pushPattern) { day.pushes += 1 }

              if command.contains(pullRequestPattern) { day.pullRequests += 1 }
            }
          }
        }

        if let toolResult { count { countLines(toolResult, into: &$0) } }

        // A call made before the session was resumed sits in another file, so its command is unknown here.
        let call = (results.first?["tool_use_id"] as? String).flatMap { calls[$0] }

        if decidedByUser, !isQuestionAnswer, call?.name != "AskUserQuestion" {
          count { day in
            day.permissionPrompts += 1

            guard let call else { return }

            day.tools[call.name, default: DayStats.ToolCounts()].asked += 1
            day.askedCommands[call.name == "Bash" ? call.command.map(commandKey) ?? call.name : call.name, default: 0] += 1
          }
        }
      }

      guard !isAgent else { continue }

      let origin = row["turnOrigin"] as? String ?? ((row["origin"] as? [String: Any])?["kind"] as? String)?.replacingOccurrences(of: "-", with: "_")
      let isTurnLine = row["isMeta"] as? Bool != true && row["isCompactSummary"] as? Bool != true && row["isSidechain"] as? Bool != true

      if isTurnLine, Transcript.opensTurn(type: type, hasTurnPosition: row["turnPosition"] != nil, origin: (row["origin"] as? [String: Any])?["kind"] as? String, marksTurns: marksTurns) {
        closeTurn()
        turn = OpenTurn(day: day)
        previous = date
        count { day in
          day.turns += 1

          if origin == "sdk" || origin == "human" { day.prompts += 1 }
        }
        continue
      }

      if turn != nil, let last = previous {
        let gap = max(date.timeIntervalSince(last), 0)

        // Time spent waiting on the user's answer is theirs, not the turn's.
        if decidedByUser || isQuestionAnswer || gap > gapCap { turn?.broken = true }

        if !decidedByUser, !isQuestionAnswer {
          let seconds = min(gap, gapCap)
          turn?.seconds += seconds
          let start = DayStats.key(last, calendar: calendar)
          fold.days[start, default: DayStats()].workingSeconds += seconds
          fold.days[start, default: DayStats()].hours[calendar.component(.hour, from: last)] += seconds
        }
      }

      previous = date
    }

    closeTurn()

    if !isAgent, let firstDay { fold.days[firstDay, default: DayStats()].sessions[entrypoint ?? "", default: 0] += 1 }

    return fold
  }

  nonisolated(unsafe) static let commitPattern = /\bgit\b[^|;&]*\bcommit\b/
  nonisolated(unsafe) static let pushPattern = /\bgit\b[^|;&]*\bpush\b/
  nonisolated(unsafe) static let pullRequestPattern = /\bgh\s+pr\s+create\b/

  /// Lines from an edit's patch, a Bash edit's hunks, or a created file's content.
  static func countLines(_ result: [String: Any], into day: inout DayStats) {
    let patch = (result["structuredPatch"] as? [[String: Any]] ?? []).flatMap { $0["lines"] as? [String] ?? [] }
    let hunks = (result["bashEditDiff"] as? [String: Any])?["files"] as? [[String: Any]] ?? []
    var lines = patch + hunks.flatMap { ($0["hunks"] as? [[String: Any]] ?? []).flatMap { $0["lines"] as? [String] ?? [] } }

    if result["type"] as? String == "create", patch.isEmpty, let text = result["content"] as? String, !text.isEmpty {
      lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }

      if text.hasSuffix("\n") { lines.removeLast() }
    }

    day.linesAdded += lines.count { $0.hasPrefix("+") }
    day.linesRemoved += lines.count { $0.hasPrefix("-") }

    if !lines.isEmpty, let path = result["filePath"] as? String { day.files.insert(path) }

    for file in hunks {
      if let path = file["filePath"] as? String { day.files.insert(path) }
    }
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
