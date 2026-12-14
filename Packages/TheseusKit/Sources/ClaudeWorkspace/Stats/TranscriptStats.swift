import Foundation

/// Folds a transcript into per-day counters. A fold's state carries over, so a transcript that grew is folded from where it stopped.
enum TranscriptStats {
  /// Longer gaps inside a turn are sleep or a lost connection, not work.
  static let gapCap: Double = 30 * 60

  struct Fold: Sendable {
    var days: [String: DayStats] = [:]
    var buckets: [Int: [String: Bucket]] = [:]
    var turns: [TurnCost] = []
    /// The first working directory a row records, which files the transcript under its project.
    var workingDirectory: String?
  }

  struct OpenTurn: Codable, Sendable {
    var day: String
    var seconds: Double = 0
    var broken = false
    var cost: TurnCost
  }

  struct Call: Codable, Sendable {
    var name: String
    var command: String?
  }

  /// Where a fold stopped: the bytes folded, which end at a line break, the counters so far, the turn still open and the calls
  /// whose results have not come yet.
  struct State: Codable, Sendable {
    var isAgent: Bool
    var offset = 0
    var marksTurns = false
    var days: [String: DayStats] = [:]
    var workingDirectory: String?
    var countedMessages: Set<String> = []
    var calls: [String: Call] = [:]
    var turn: OpenTurn?
    var previous: Date?
    var firstDay: String?
    var entrypoint: String?
    var buckets: [Int: [String: Bucket]] = [:]
    var turns: [TurnCost] = []
    /// What the waste rules need from the replies and results before the next reply.
    var lastReply: Date?
    var lastModel: String?
    var compactedSinceReply = false
    var failureRun = 0
    var inFailedBuild = false
    /// The skill the current turn called last.
    var skill: String?

    init(isAgent: Bool) { self.isAgent = isAgent }

    /// The counters with the open turn closed and the session counted.
    var fold: Fold {
      var days = days
      var turns = turns

      if let turn { TranscriptStats.close(turn, into: &days, turns: &turns) }

      if !isAgent, let firstDay { days[firstDay, default: DayStats()].sessions[entrypoint ?? "", default: 0] += 1 }

      return Fold(days: days, buckets: buckets, turns: turns, workingDirectory: workingDirectory)
    }
  }

  static let turnMarker = Data(#""turnPosition":"#.utf8)

  /// Folds the lines `file` gained since `saved`, or the whole file when there is no saved state, it shrank, or it began marking turns.
  static func fold(_ file: URL, from saved: State?, calendar: Calendar) throws -> State {
    let data = try Data(contentsOf: file, options: .alwaysMapped)

    if let saved, saved.offset <= data.count {
      let added = data[saved.offset...]

      if saved.marksTurns || added.range(of: turnMarker) == nil { return fold(added, into: saved, calendar: calendar) }
    }

    return fold(data, into: State(isAgent: file.deletingLastPathComponent().lastPathComponent == "subagents"), calendar: calendar)
  }

  static func fold(_ data: Data, isAgent: Bool, calendar: Calendar) -> Fold { fold(data, into: State(isAgent: isAgent), calendar: calendar).fold }

  private static func close(_ open: OpenTurn, into days: inout [String: DayStats], turns: inout [TurnCost]) {
    days[open.day, default: DayStats()].turnSeconds.append(open.seconds)

    if !open.cost.tokens.isEmpty { turns.append(open.cost) }

    if !open.broken { days[open.day, default: DayStats()].longestRunSeconds = max(days[open.day]?.longestRunSeconds ?? 0, open.seconds) }
  }

  /// Agent transcripts count toward tokens and tools but not turns, time, prompts or sessions, since the parent's turn stays open while
  /// they run. Only whole lines are folded; a line still being written waits for the next fold.
  static func fold(_ data: Data, into state: State, calendar: Calendar) -> State {
    var fold = state
    guard let end = data.lastIndex(of: 0x0A) else { return fold }

    let lines = data[..<end]
    let isAgent = fold.isAgent
    fold.offset = end + 1
    fold.marksTurns = fold.marksTurns || lines.range(of: turnMarker) != nil
    let marksTurns = fold.marksTurns

    func closeTurn() {
      guard let open = fold.turn else { return }

      // Taken out first so neither copies, since the two borrows of `fold` would overlap.
      var days = fold.days
      var turns = fold.turns
      fold.days = [:]
      fold.turns = []
      close(open, into: &days, turns: &turns)
      fold.days = days
      fold.turns = turns
      fold.turn = nil
    }

    for line in lines.split(separator: 0x0A) {
      let parsed: Any

      do {
        parsed = try JSONSerialization.jsonObject(with: line)
      } catch {
        continue
      }

      guard let row = parsed as? [String: Any], let date = timestamp(row["timestamp"]) else { continue }

      let day = DayStats.key(date, calendar: calendar)
      let type = row["type"] as? String
      let message = row["message"] as? [String: Any]
      let content = message?["content"] as? [[String: Any]] ?? []

      func count(_ change: (inout DayStats) -> Void) { change(&fold.days[day, default: DayStats()]) }

      if fold.workingDirectory == nil, let cwd = row["cwd"] as? String { fold.workingDirectory = cwd }

      if fold.firstDay == nil { fold.firstDay = day }

      if fold.entrypoint == nil { fold.entrypoint = row["entrypoint"] as? String }

      if type == "system", row["subtype"] as? String == "compact_boundary" {
        count { $0.compactions += 1 }
        fold.compactedSinceReply = true
      }

      if type == "assistant", row["isApiErrorMessage"] as? Bool == true { count { $0.apiErrors += 1 } }

      if type == "assistant", let id = message?["id"] as? String, let model = message?["model"] as? String, model != "<synthetic>", fold.countedMessages.insert(id).inserted, let usage = message?["usage"] as? [String: Any] {
        let speed = usage["speed"] as? String
        let creation = usage["cache_creation"] as? [String: Any]
        let written = usage["cache_creation_input_tokens"] as? Int ?? 0
        let longWrite = creation?["ephemeral_1h_input_tokens"] as? Int ?? 0
        let tokens = TokenCounts(
          input: usage["input_tokens"] as? Int ?? 0,
          output: usage["output_tokens"] as? Int ?? 0,
          cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0,
          write5m: creation?["ephemeral_5m_input_tokens"] as? Int ?? max(written - longWrite, 0),
          write1h: longWrite
        )
        var bucket = Bucket(tokens: tokens, replies: 1)

        if let waste = waste(tokens, model: model, at: date, state: fold) { bucket.waste[waste.kind] = waste.tokens }

        if let skill = fold.skill { bucket.skills[skill] = tokens }

        fold.buckets[Bucket.start(date), default: [:]][model, default: Bucket()].add(bucket)
        fold.turn?.cost.tokens[model, default: TokenCounts()].add(tokens)
        fold.lastReply = date
        fold.lastModel = model
        fold.compactedSinceReply = false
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
          fold.calls[id] = Call(name: name, command: input?["command"] as? String)

          if name == "Skill" { fold.skill = input?["skill"] as? String ?? "" }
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
          let call = (result["tool_use_id"] as? String).flatMap { fold.calls[$0] }
          let failed = result["is_error"] as? Bool == true
          fold.failureRun = failed ? fold.failureRun + 1 : 0

          if call?.name == "Bash", call?.command?.contains(buildPattern) == true { fold.inFailedBuild = failed }

          count { day in
            day.toolResults += 1

            if failed { day.toolErrors += 1 }

            if let call, failed { day.tools[call.name, default: DayStats.ToolCounts()].failures += 1 }
          }
        }

        // A call made before the session was resumed sits in another file, so its command is unknown here.
        let call = (results.first?["tool_use_id"] as? String).flatMap { fold.calls[$0] }

        if decidedByUser, !isQuestionAnswer, call?.name != "AskUserQuestion" {
          count { day in
            day.permissionPrompts += 1

            guard let call else { return }

            day.tools[call.name, default: DayStats.ToolCounts()].asked += 1
            day.askedCommands[call.name == "Bash" ? call.command.map(commandKey) ?? call.name : call.name, default: 0] += 1
          }
        }

        for result in results {
          if let id = result["tool_use_id"] as? String { fold.calls[id] = nil }
        }
      }

      guard !isAgent else { continue }

      let origin = row["turnOrigin"] as? String ?? ((row["origin"] as? [String: Any])?["kind"] as? String)?.replacingOccurrences(of: "-", with: "_")
      let isTurnLine = row["isMeta"] as? Bool != true && row["isCompactSummary"] as? Bool != true && row["isSidechain"] as? Bool != true

      if isTurnLine, Transcript.opensTurn(type: type, hasTurnPosition: row["turnPosition"] != nil, origin: (row["origin"] as? [String: Any])?["kind"] as? String, marksTurns: marksTurns) {
        closeTurn()
        let text = (message?["content"] as? String) ?? content.first { $0["type"] as? String == "text" }?["text"] as? String
        let prompt = type == "user" ? text?.split(separator: "\n").first.map { String($0.prefix(200)) } : nil
        fold.turn = OpenTurn(day: day, cost: TurnCost(start: date, prompt: prompt))
        fold.failureRun = 0
        fold.inFailedBuild = false
        fold.skill = nil
        fold.previous = date
        count { day in
          day.turns += 1

          if origin == "sdk" || origin == "human" { day.prompts += 1 }
        }
        continue
      }

      if fold.turn != nil, let last = fold.previous {
        let gap = max(date.timeIntervalSince(last), 0)

        // Time spent waiting on the user's answer is theirs, not the turn's.
        if decidedByUser || isQuestionAnswer || gap > gapCap { fold.turn?.broken = true }

        if !decidedByUser, !isQuestionAnswer {
          let seconds = min(gap, gapCap)
          fold.turn?.seconds += seconds
          let start = DayStats.key(last, calendar: calendar)
          fold.days[start, default: DayStats()].workingSeconds += seconds
          fold.days[start, default: DayStats()].hours[calendar.component(.hour, from: last)] += seconds
          fold.buckets[Bucket.start(last), default: [:]][fold.lastModel ?? "", default: Bucket()].workingSeconds += seconds
        }
      }

      fold.previous = date
    }

    return fold
  }

  nonisolated(unsafe) static let buildPattern = /xcodebuild|swift\s+(?:test|build)|npm\s+(?:run\s+)?(?:test|build)|install\.sh|pytest|\btsc\b/

  /// The waste class of a reply, from the state the rows before it left, and the tokens that class counts.
  static func waste(_ tokens: TokenCounts, model: String, at date: Date, state: State) -> (kind: WasteKind, tokens: TokenCounts)? {
    let context = tokens.context

    if let last = state.lastReply, context > 30_000, tokens.cacheRead * 2 < context, !state.compactedSinceReply, state.lastModel == model, date.timeIntervalSince(last) > 3600 {
      return (.coldResume, TokenCounts(input: tokens.input, write5m: tokens.write5m, write1h: tokens.write1h))
    }

    if state.failureRun >= 3 { return (.retryLoop, tokens) }

    if state.inFailedBuild { return (.failedBuild, tokens) }

    if context > 200_000 { return (.largeContext, tokens.inputSide) }

    return nil
  }

  /// A Bash command's first two words, after any leading `cd ... &&`.
  static func commandKey(_ command: String) -> String {
    var rest = Substring(command.trimmingCharacters(in: .whitespacesAndNewlines))

    if rest.hasPrefix("cd "), let joint = rest.range(of: "&&") { rest = rest[joint.upperBound...] }

    return rest.split(whereSeparator: \.isWhitespace).prefix(2).joined(separator: " ")
  }

  private static func timestamp(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }

    for format in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), .iso8601] {
      do {
        return try Date(text, strategy: format)
      } catch {
        continue
      }
    }

    return nil
  }
}
