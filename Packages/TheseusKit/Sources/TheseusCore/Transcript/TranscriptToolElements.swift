import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// How a background subagent's notice reads for each status that ends it, and its phrase in `ToolPhrases`.
private let agentEndings = [
  "completed": (verb: "Background subagent completed", name: "SubagentFinished"),
  "failed": (verb: "Background subagent failed", name: "SubagentFailed"),
  "killed": (verb: "Background subagent stopped", name: "SubagentStopped")
]

extension TurnBuilding {
  /// The rows a prompt the app or a subagent sent reads as, each folding with the calls around it. An empty `name` leaves a row out of a group's summary.
  /// A note that a session this one started finished a turn reads "Message from nested session" and its title, and opens to its report;
  /// the desktop app's request to report back on those sessions reads "The app asked Claude to report back".
  /// A subagent's hand-back reads "Message from subagent" and the agent's description, and opens to the report.
  /// Its notice that it ended reads "Background subagent completed · Seed transcripts · took 4m 1s", with the branch of a worktree it worked in
  /// after that and its path as the tooltip, or says it failed or was stopped. It opens to the report the notice carries when no hand-back brought it; otherwise a click shows
  /// the subagent's conversation.
  func messages(id: String, text: String, kind: PromptKind, handback: Handback?, context: Context) -> [(row: ToolRow, detail: [DetailBlock], name: String)] {
    if let handback {
      let task = context.agents.values.first { $0.taskId == handback.agentId }
      let row = ToolRow(id: id, verb: String(localized: .transcriptMessageFromSubagent), target: task?.description ?? "", isExpanded: isOpen(id))
      return [(row, [.report(handback.report)], "SubagentMessage")]
    }

    var rows: [(row: ToolRow, detail: [DetailBlock], name: String)] = []
    let rowId = { rows.isEmpty ? id : "\(id)#\(rows.count)" }

    // One prompt can carry several notices, each in tags of its own.
    for notice in kind.notices {
      guard let ending = notice.status.flatMap({ agentEndings[$0] }), let summary = notice.summary, !EnglishMarkers.isWaitingOnBackgroundWork(summary),
            let task = context.agents.values.first(where: { $0.kind == .agent && $0.taskId == notice.taskId }) else { continue }

      let took = notice.duration.map { "took " + durationText($0) }
      let branch = notice.worktreeBranch.map { "on " + $0 }
      var row = ToolRow(id: rowId(), verb: [ending.verb, task.description, took, branch].compactMap { $0 }.joined(separator: " \u{B7} "), target: "", isExpanded: isOpen(rowId()))
      row.tooltip = notice.worktreePath.map { displayPath($0, abbreviated: false) } ?? ""

      guard notice.report.isEmpty || context.handedBack.contains(notice.taskId) else {
        rows.append((row, [.report(notice.report)], ending.name))
        continue
      }

      row.opens = false
      row.isExpanded = false
      row.agent = task.id
      rows.append((row, [], ending.name))
    }

    for finished in EnglishMarkers.finishedSessions(text) {
      let row = ToolRow(id: rowId(), verb: "Message from nested session", target: finished.title, isExpanded: isOpen(rowId()))
      rows.append((row, [.report(finished.report)], "SubagentMessage"))
    }

    if let event = text.firstMatch(of: /<side-sessions-event>([\s\S]*?)<\/side-sessions-event>/) {
      let row = ToolRow(id: rowId(), verb: "The app asked Claude to report back", target: "", isExpanded: isOpen(rowId()))
      rows.append((row, [.report(String(event.1).trimmingCharacters(in: .whitespacesAndNewlines))], ""))
    }

    return rows
  }
}

extension ConversationBuilder {
  /// A run of calls as one summary sentence, "Ran 4 commands, edited a file, 1 failed", or as the `live` activity while the turn runs.
  func group(_ run: ArraySlice<Entry>, live: Activity?, context: Context) -> [TranscriptElement] {
    var elements: [TranscriptElement] = []
    var rows: [(row: ToolRow, detail: [DetailBlock])] = []
    var calls: [(name: String, target: String)] = []

    for entry in run {
      if case .prompt(let id, let text, let kind, _, _, _, let handback) = entry {
        for message in messages(id: id, text: text, kind: kind, handback: handback, context: context) {
          rows.append((message.row, message.row.isExpanded ? message.detail : []))

          if !message.name.isEmpty { calls.append((message.name, "")) }
        }
      }

      guard case .tool(let id, let name, let input, let kind, let call) = entry else { continue }

      let row = row(id: id, name: name, input: input, kind: kind, call: call, context: context)
      rows.append((row, row.isExpanded ? toolDetail(id: id, name: name, input: input, kind: kind, call: call) + context.shellLink(id) : []))
      // A Write that replaced a file counts as an edit. A call that did not do its work counts apart, at the summary's end.
      if ![.notDone, .stopped].contains(row.state) { calls += (isUpdate(kind, call: call) ? [ToolName.edit] : phraseNames(name, input: input)).map { ($0, toolPath(kind, input: input) ?? row.target) } }
    }

    let id = "group/\(rows[0].row.id)"
    let isExpanded = isOpen(id, hasRows: true)
    let denied = rows.count { $0.row.note.hasPrefix("Denied") }
    let failed = rows.count { [.failed, .notDone].contains($0.row.state) } - denied
    let stopped = rows.count { $0.row.state == .stopped }
    let text = [toolSummary(calls), denied > 0 ? "\(denied) denied" : "", failed > 0 ? "\(failed) failed" : "", stopped > 0 ? "\(stopped) stopped" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    let summary = text.prefix(1).uppercased() + text.dropFirst()

    let reads = Set(calls.filter { $0.name == ToolName.read }.map { ($0.target as NSString).lastPathComponent })
    let file = reads.count == 1 && summary.hasSuffix("read \(reads.first!)") ? reads.first! : ""
    let header = GroupRow(id: id, summary: summary, file: file, added: rows.reduce(0) { $0 + $1.row.added }, removed: rows.reduce(0) { $0 + $1.row.removed }, isExpanded: isExpanded, activity: live, thumbnails: rows.flatMap(\.row.thumbnails))
    elements.append(TranscriptElement(id: id, kind: .group(header)))
    guard isExpanded else { return elements }

    // The header's activity already names a lone running call, so its row would say the same thing twice; only its detail follows.
    let isNamedByHeader = live != nil && rows.count == 1 && rows[0].row.state == .running

    for (index, entry) in rows.enumerated() {
      let isLast = index == rows.count - 1

      if !isNamedByHeader {
        elements.append(TranscriptElement(id: entry.row.id, kind: .tool(entry.row), spacing: index == 0 ? 8 : 0, box: BoxSlot(isFirst: index == 0, isLast: isLast && entry.detail.isEmpty)))
      }

      if !entry.detail.isEmpty {
        elements.append(TranscriptElement(id: "\(entry.row.id)/detail", kind: .detail(entry.detail), spacing: isNamedByHeader ? 8 : 0, box: BoxSlot(isFirst: isNamedByHeader, isLast: isLast)))
      }
    }

    return elements
  }

  /// The questions with the answers picked, or one row when the user answered in the chat instead.
  func question(id: String, call: ToolCall, into built: inout BuiltTurn, context: Context) {
    let answers = call.output?["answers"]?.object ?? [:]
    let questions = (call.input["questions"]?.array ?? []).map { item in
      let text = item["question"]?.string ?? ""
      return (text: text, header: item["header"]?.string ?? text, answer: answers[text]?.string ?? answers[text]?.array?.compactMap(\.string).joined(separator: ", "))
    }

    // The CLI fills in this answer for a question the user skipped by sending a message; Theseus refuses the form for a reply typed in the prompt.
    if questions.contains(where: { $0.answer.map(EnglishMarkers.isUnanswered) == true }) || call.result?.text.hasPrefix(ownWordsPrefix) == true {
      var row = row(id: id, name: call.name, input: call.input, kind: call.kind, call: call, context: context)
      row.verb = "Asked " + questions.map { "\u{201C}\($0.header)\u{201D}" }.joined(separator: ", ")
      row.target = ""
      row.state = .completed
      row.note = String(localized: .transcriptRepliedInChat)
      built.elements.append(TranscriptElement(id: id, kind: .tool(row)))

      if row.isExpanded { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail([.report(questions.map(\.text).joined(separator: "\n\n"))]), spacing: 8)) }

      return
    }

    built.elements.append(TranscriptElement(id: id, kind: .question(questions.map { AnsweredQuestion(question: $0.text, answer: $0.answer) }), box: BoxSlot(isFirst: true, isLast: true)))
  }

  /// A review's findings in a card. A report of what was done about them is one row, "Code review 1 fixed, 5 skipped", that opens to its card.
  func review(id: String, call: ToolCall, into built: inout BuiltTurn, context: Context) {
    let items = call.input["findings"]?.array ?? []
    let level = call.input["level"]?.string.map { ($0 == "xhigh" ? "Extra high" : $0.capitalized) + " effort" }
    let total = items.count == 1 ? "1 finding" : "\(items.count) findings"
    let findings = items.enumerated().map { index, item in
      let findingId = "\(id)/\(index)"
      let title = item["short_summary"]?.string ?? oneLine(item["summary"]?.string ?? "", limit: 80)
      let detail = [item["summary"]?.string, item["failure_scenario"]?.string].compactMap { $0 }.joined(separator: "\n\n")
      var outcome = item["outcome"]?.string

      if outcome == nil {
        let key = findingKey(item)
        outcome = context.outcomes[key]
        built.findingOutcomes.updateValue(outcome, forKey: key)
      }

      return ReviewFinding(id: findingId, file: ((item["file"]?.string ?? "") as NSString).lastPathComponent, title: title, detail: detail, severity: item["severity"]?.string, outcome: outcome, isExpanded: isOpen(findingId))
    }
    let card = TranscriptElement(id: id, kind: .review(ReviewCard(heading: [level, total].compactMap { $0 }.joined(separator: ", "), findings: findings)), box: BoxSlot(isFirst: true, isLast: true))

    guard items.contains(where: { $0["outcome"] != nil }) else { return built.elements.append(card) }

    let counts = [("fixed", "fixed"), ("skipped", "skipped"), ("no_change_needed", "needed no change")].compactMap { outcome, words in
      let count = findings.count { $0.outcome == outcome }
      return count > 0 ? "\(count) \(words)" : nil
    }
    let rowId = "\(id)/outcome"
    let isExpanded = isOpen(rowId, hasRows: true)
    built.elements.append(TranscriptElement(id: rowId, kind: .group(GroupRow(id: rowId, summary: [String(localized: .transcriptCodeReview), counts.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " "), isExpanded: isExpanded))))

    if isExpanded {
      var open = card
      open.spacing = 8
      built.elements.append(open)
    }
  }
}

extension TurnBuilding {
  func row(id: String, name: String, input: JSONValue, kind: ToolKind, call: ToolCall?, context: Context) -> ToolRow {
    guard let call else { return buildRow(id: id, name: name, input: input, kind: kind, call: nil, context: context) }

    let isPending = context.pending.contains { $0.toolUseId == id }
    let key = CallCache.RowKey(call: CallCache.CallState(call), level: level, isOpen: isOpen(id), isPending: isPending, isRunning: context.layout.isRunning, agent: AgentState(context.agents[id], isLive: context.isLive))
    return calls.rows.value(id, key: key) { buildRow(id: id, name: name, input: input, kind: kind, call: call, context: context) }
  }

  private func buildRow(id: String, name: String, input: JSONValue, kind: ToolKind, call: ToolCall?, context: Context) -> ToolRow {
    let names = phraseNames(name, input: input)
    let phrase = toolPhrase(for: names.count == 1 ? names[0] : name)
    var target = toolTarget(name, input: input)
    let duration = call?.duration.map(durationText)

    // A session this one started reads as its title.
    if kind == .sessionAction, let sessionId = input["session_id"]?.string {
      let started = context.transcript.toolCalls.first { $0.kind == .startSession && $0.result?.text.contains(sessionId) == true }
      target = started?.input["title"]?.string ?? ""
    }

    let status = self.status(id: id, kind: kind, call: call, phrase: phrase, context: context)
    var row = ToolRow(id: id, verb: status.verb, target: target, isExpanded: isOpen(id))
    row.state = status.state
    var notes = status.isDenied ? ["Denied"] : []
    var tips: [String] = []

    if context.agents[id] != nil {
      row.opens = false
      row.isExpanded = false
      row.agent = id
    }

    if let task = context.agents[id], !task.isBackground {
      // While it runs, the summary is the agent's own one-line status; once it ends, it is the final report.
      if task.status.isActive, let summary = task.summary { notes.append(summary) }

      if let type = task.subagentType { notes.append(type) }

      if let usage = task.usage {
        notes.append(usage.toolUses == 1 ? "1 tool use" : "\(usage.toolUses) tool uses")
        notes.append(tokenCount(usage.totalTokens, locale: locale))
      }
    }

    if let command = input["command"]?.string, [.shell, .terminal].contains(kind) {
      row.copy = CopySource(title: String(localized: .transcriptCopyCommand), text: command)
      tips.append(command)
    } else if let path = toolPath(kind, input: input) {
      row.copy = copySource(path: path)
      tips.append(displayPath(path, abbreviated: false))
    } else if kind == .shownFile, let path = input["path"]?.string {
      row.copy = copySource(path: path)
      row.file = path
      row.opens = false
      row.isExpanded = false
      tips.append(displayPath(path, abbreviated: false))
    } else if !target.isEmpty {
      tips.append(target)
    }

    // A result with no text, such as ToolSearch's tool references, leaves nothing to open. The text check keeps big results cheap.
    if row.opens, call?.result?.text.allSatisfy(\.isWhitespace) == true, toolDetail(id: id, name: name, input: input, kind: kind, call: call).isEmpty {
      row.opens = false
      row.isExpanded = false
    }

    // A polled task's state: "running", "completed".
    if kind == .taskOutput, let status = call?.result?.text.firstMatch(of: /<status>([^<]*)<\/status>/) { notes.append(status.1.replacingOccurrences(of: "_", with: " ")) }

    if let duration {
      tips.append(duration)

      if level == .everything { notes.append(duration) }
    }

    // A command reads as its description as written; the row's mark shows whether it runs or finished.
    if kind == .shell, let description = input["description"]?.string, !description.isEmpty, row.verb == phrase.past || row.verb == phrase.present {
      row.verb = description
      row.target = ""
    }

    // A browser batch reads as the actions in it.
    if names.count > 1 {
      row.verb = toolSummary(names.map { ($0, "") })
      row.target = ""
    }

    row.note = notes.joined(separator: " \u{B7} ")
    row.tooltip = tips.joined(separator: "\n")
    row.added = call?.lineDelta?.added ?? 0
    row.removed = call?.lineDelta?.removed ?? 0
    row.thumbnails = thumbnails(call?.result ?? [], id: id)
    return row
  }

  /// Whether a call runs, waits, finished, failed or was stopped, and the verb that says so.
  private func status(id: String, kind: ToolKind, call: ToolCall?, phrase: ToolPhrase, context: Context) -> (state: ToolRow.State, verb: String, isDenied: Bool) {
    let task = context.agents[id]

    if call?.status == .failed {
      // The CLI wraps a call it refused before running in tool_use_error.
      // A print-mode CLI records no kind for a call its user interrupted, only the interruption line as its result.
      let halt = call?.halt ?? (EnglishMarkers.isInterruption(call?.result?.text ?? "") ? .stopped : nil)

      // Only a command runs before it fails; any other tool that reports an error did not do what its verb says.
      // So does a subagent, which reads in the present because it did not finish.
      let ran = halt == nil && ([.shell, .terminal].contains(kind) || task != nil) && call?.result?.text.hasPrefix("<tool_use_error>") != true
      let isDenied = halt == .denied

      if halt == .stopped { return (.stopped, phrase.present, isDenied) }

      guard ran else { return (.notDone, phrase.failed, isDenied) }

      return (.failed, task == nil ? phrase.past : phrase.present, isDenied)
    }

    // A question waits on an answer, not an approval, so its row reads as running.
    if call?.status != .completed, kind != .question, context.pending.contains(where: { $0.toolUseId == id }) { return (.waiting, phrase.present, false) }

    // A background agent's call returns as soon as the agent starts, so its task says whether it runs, finished, failed or was stopped.
    if let task {
      if task.status.isActive { return (context.layout.isRunning || task.isBackground && context.isLive ? .running : .stopped, phrase.present, false) }

      if task.status == .completed { return (.completed, phrase.past, false) }

      return (task.status == .failed ? .failed : .stopped, phrase.present, false)
    }

    if call?.status == .completed { return (.completed, isUpdate(kind, call: call) ? "Updated" : phrase.past, false) }

    return (context.layout.isRunning ? .running : .stopped, phrase.present, false)
  }

  /// A Write whose file already existed, which the CLI reports as an update.
  fileprivate func isUpdate(_ kind: ToolKind, call: ToolCall?) -> Bool {
    kind == .file(.write) && call?.output?["type"]?.string == "update"
  }
}
