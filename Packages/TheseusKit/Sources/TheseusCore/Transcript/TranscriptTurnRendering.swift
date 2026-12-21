import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// The Local Network notice's link, which opens System Settings at that privacy pane.
public let localNetworkSettingsLink = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"

/// The turn's last `wrap_up` call, read as its recap, question and reply buttons. An earlier turn's `wrap_up` leaves its question as a row.
public func nextStep(of turn: Turn, in transcript: Transcript) -> NextStep? {
  let wrapUp = turn.items.reversed().lazy.compactMap { item -> ToolCall? in
    guard case .toolCall(let callId) = item.content else { return nil }
    return transcript.toolCall(callId).flatMap { $0.kind == .wrapUp ? $0 : nil }
  }.first

  return wrapUp.map { NextStep(input: $0.input) }
}

/// The uuids of a turn's replies the CLI wrote for requests that failed after their retries, apart from a usage limit's.
func failedRequests(in turn: Turn, of transcript: Transcript) -> Set<String> {
  Set(transcript.messages[turn.messageRange].filter { $0.raw["error"] != nil && $0.raw["error"]?.string != "rate_limit" }.compactMap(\.uuid))
}

/// The lines of a turn the user should not miss, by item id: the CLI's warning notices, and its replies for requests that failed.
public func warnings(in turn: Turn, of transcript: Transcript) -> [(id: String, text: String)] {
  let failed = failedRequests(in: turn, of: transcript)

  return turn.items.compactMap { item in
    switch item.content {
    case .notice(let type, let line):
      guard let notice = TranscriptBuilder.notice(type, line), notice.isWarning else { return nil }

      return (item.id, notice.text)
    case .text(let text) where failed.contains(item.messageId):
      return (item.id, text.trimmingCharacters(in: .whitespacesAndNewlines))
    default:
      return nil
    }
  }
}

/// The images among a prompt's or a result's blocks, with the ids their rows use.
public func thumbnails(_ blocks: [ContentBlock], id: String) -> [Thumbnail] {
  blocks.enumerated().compactMap { index, block in
    guard case .image(.base64(let data, _)) = block else { return nil }

    return Thumbnail(id: "\(id)/\(index)", data: data)
  }
}

extension TranscriptBuilder {
  enum Opening {
    case element(TranscriptElement)
    case entry(Entry)
  }

  enum Entry {
    case reply(id: String, text: String)
    case thought(id: String, text: String)
    case prompt(id: String, text: String, kind: PromptKind, images: [Thumbnail], paths: [String] = [], origin: String?, handback: Handback?)
    /// The CLI compacted the conversation here, on its own when `trigger` is `auto`.
    case compaction(id: String, trigger: String?)
    /// The CLI's own message that a usage limit stopped the turn.
    case limit(id: String, text: String)
    /// A line the CLI wrote for the user, as `notice(_:_:)` words it.
    case notice(id: String, symbol: String, text: String, source: String, link: URL?, action: String? = nil, isWarning: Bool = false)
    /// A call's row; `call` is nil while its block streams.
    case tool(id: String, name: String, input: JSONValue, kind: ToolKind, call: ToolCall?)
    /// An answered AskUserQuestion.
    case question(id: String, call: ToolCall)
    /// A finished SendUserFile.
    case sentFile(id: String, call: ToolCall)
    /// A finished ReportFindings.
    case review(id: String, call: ToolCall)
    /// A finished `show_widget`.
    case widget(id: String, call: ToolCall)
  }

  /// A row with rows of its own opens from Verbose up, any other row only at Everything, and a click flips either.
  func isOpen(_ id: String, hasRows: Bool = false) -> Bool {
    let opensAtLevel = level == .everything || (hasRows && level == .verbose)
    return opensAtLevel != toggled.contains(id)
  }

  /// The turn's prompt is its first echoed message, and its attached files' paths are kept under that message's uuid.
  func attachedPaths(of turn: Turn, context: Context) -> [String] {
    context.transcript.messages[turn.messageRange].first { $0.raw["isReplay"]?.bool == true }?.uuid.flatMap { context.attachedPaths[$0] } ?? []
  }

  func opening(of turn: Turn, context: Context) -> Opening? {
    guard scope == .conversation else { return nil }

    guard let prompt = turn.prompt, let promptKind = turn.promptKind else { return nil }

    if let run = promptKind.shell {
      guard !context.layout.isAttached else { return nil }

      return .element(TranscriptElement(id: "\(turn.id)/shell", kind: .shell(command: run.command, output: run.output), spacing: 22))
    }

    let id = "\(turn.id)/prompt"
    let text = prompt.text

    // A subagent's message that opens the turn folds with the turn's first calls.
    if !messages(id: id, text: text, kind: promptKind, handback: turn.handback, context: context).isEmpty {
      return .entry(.prompt(id: id, text: text, kind: promptKind, images: [], origin: turn.origin, handback: turn.handback))
    }

    guard let kind = promptElement(text, kind: promptKind, images: thumbnails(prompt, id: id), paths: attachedPaths(of: turn, context: context), origin: turn.origin, id: id, folder: context.folder) else { return nil }

    return .element(TranscriptElement(id: id, kind: kind, spacing: 22))
  }

  func buildTurn(_ turn: Turn, opening: Opening?, streaming: [StreamingMessage.Block], context: Context, groups: RunningGroups? = nil) -> BuiltTurn {
    if scope == .activity { return buildActivityTurn(turn, context: context) }

    if context.layout.isRunning {
      runningProse.prepare(.init(turn: turn.id, runs: context.layout.runs, toggled: toggled))
    }

    var leading: [Entry] = []

    if case .entry(let entry) = opening { leading.append(entry) }

    // The CLI writes a request that failed after its retries as an assistant reply, and its message that a usage limit was hit too.
    let limits = Set(context.transcript.messages[turn.messageRange].filter { $0.raw["error"]?.string == "rate_limit" }.compactMap(\.uuid))
    let failed = failedRequests(in: turn, of: context.transcript)
    // On a local network server, the CLI's "no route" errors usually mean macOS denied Theseus Local Network access.
    let blocked = context.isOnLocalNetwork ? limits.union(failed) : []
    var built = blocks(leading + entries(turnId: String(turn.id), items: turn.items, streaming: streaming, limits: limits, failed: failed, blocked: blocked, context: context), context: context, groups: groups)

    if case .element(let promptElement) = opening {
      // The desktop app leaves more room under a prompt than between a turn's own blocks.
      if !built.elements.isEmpty { built.elements[0].spacing = 34 }

      built.elements.insert(promptElement, at: 0)
    }

    let step = nextStep(of: turn, in: context.transcript)
    // No box for a recap that leaves the user nothing to answer, as in the desktop app; the closing message says the rest.
    let hasCard = step?.ask != nil || step?.actions.isEmpty == false

    if let step, context.layout.isLatest, hasCard, !dismissed.contains("\(turn.id)/next") {
      built.elements.append(TranscriptElement(id: "\(turn.id)/next", kind: .nextStep(step)))
    } else if let step, !context.layout.isFollowedByRun, let ask = step.ask {
      let id = "\(turn.id)/ask"
      let isExpanded = toggled.contains(id)
      built.elements.append(TranscriptElement(id: id, kind: .ask(ask, isExpanded: isExpanded), spacing: 30))

      if isExpanded, !step.recap.isEmpty { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail([.report(step.recap)]), spacing: 8)) }
    }

    if turn.status != .running, !context.layout.continuesInNext, let footer = footer(for: turn, in: context.transcript) {
      let replies = turn.items.compactMap { item -> String? in
        guard case .text(let text) = item.content, !text.allSatisfy(\.isWhitespace) else { return nil }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
      }

      built.elements.append(TranscriptElement(id: "\(turn.id)/footer", kind: .footer(TurnFooter(text: footer, replies: replies.joined(separator: "\n\n")))))
    }

    if let mode = context.layout.switchedMode { built.elements.insert(TranscriptElement(id: "\(turn.id)/mode", kind: .notice(symbol: "hand.raised", text: String(localized: .transcriptModeSwitched(mode: modeName(mode))), source: "")), at: 0) }

    for index in built.elements.indices { built.elements[index].turn = turn.id }

    return built
  }

  func buildStream(_ streaming: [StreamingMessage.Block], context: Context) -> [TranscriptElement] {
    runningProse.prepare(.init(turn: nil, runs: context.layout.runs, toggled: toggled))
    return blocks(entries(turnId: "tail", items: [], streaming: streaming, limits: [], failed: [], blocked: [], context: context), context: context).elements
  }

  /// Nil for a task notification, which the desktop app does not show, and for a prompt that holds only notes for Claude. A slash
  /// command reads as typed, and what a local one printed as a notice. A prompt sent with attached files has their `paths` on its
  /// first line, and shows the files and the text after that line.
  func promptElement(_ prompt: String, kind: PromptKind, images: [Thumbnail], paths: [String], origin: String?, id: String, folder: URL?) -> TranscriptElement.Kind? {
    guard origin != "task_notification" else { return nil }

    if let run = kind.shownShell { return .shell(command: run.command, output: run.output) }

    var prompt = prompt.unwrappedPrompt

    if let output = Self.commandOutput(prompt) {
      guard !output.isEmpty else { return nil }

      return .notice(symbol: "terminal", text: oneLine(output, limit: 120), source: output)
    }

    if let command = prompt.slashCommand { prompt = command }

    guard !prompt.allSatisfy(\.isWhitespace) || !images.isEmpty else { return nil }

    // The prompt that resumes a turn cut off by quitting is boilerplate, so it shows as a status.
    if origin == "auto_continuation" { return .notice(symbol: "arrow.clockwise", text: String(localized: .transcriptContinuing), source: prompt) }

    let symbols = ["scheduled": "clock", "peer": "arrow.left.arrow.right"]
    guard let symbol = origin.flatMap({ symbols[$0] }) else {
      let sent = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
      let line = PromptAttachment.text("", paths: paths)
      guard let folder, !paths.isEmpty, sent.hasPrefix(line) else { return .prompt(sent, images: images, isExpanded: unfolded.contains(id)) }

      // Files attached in the prompt field show as they did there.
      let typed = sent.dropFirst(line.count).trimmingCharacters(in: .whitespacesAndNewlines)
      return .prompt(typed, images: images, files: paths.map { FilePaths.resolve($0, in: folder) }, source: sent, isExpanded: unfolded.contains(id))
    }

    var line = prompt

    // A notice wraps its one-line summary in tags.
    if let start = prompt.range(of: "<summary>"), let end = prompt.range(of: "</summary>", range: start.upperBound..<prompt.endIndex) {
      line = String(prompt[start.upperBound..<end.lowerBound])
    }

    return .notice(symbol: symbol, text: oneLine(line.replacing(/<[^>]+>/, with: ""), limit: 120), source: prompt)
  }

  /// What a local slash command printed, without its color codes. Nil for text that holds no output; a CLI before the `local_command`
  /// line wrote it as a prompt.
  private static func commandOutput(_ text: String) -> String? {
    guard let output = text.firstMatch(of: /<local-command-(stdout|stderr)>([\s\S]*?)<\/local-command-\1>/) else { return nil }

    return String(output.2).replacing(/\u{1B}\[[0-9;]*[A-Za-z]/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// How a line the CLI wrote for the user reads: "Connection lost while your computer was asleep · retry 2 of 10", a note such as an idle
  /// compaction, a local command's output, "Pull request owner/repo#12", which links to it, the CLI's own words on a switch to another
  /// model, one of its notifications, or that a full disk kept the transcript from being saved. Nil for a line with nothing to show.
  /// A warning, which the user should not miss, keeps its whole text on one line.
  static func notice(_ type: String, _ line: JSONValue) -> (symbol: String, text: String, source: String, link: URL?, isWarning: Bool)? {
    func warning(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }

    switch type {
    case "api_error":
      guard let error = line["error"]?["formatted"]?.string ?? line["error"]?["message"]?.string else { return nil }

      let retry = line["retryAttempt"]?.int.flatMap { attempt in line["maxRetries"]?.int.map { "retry \(attempt) of \($0)" } }
      return ("exclamationmark.triangle", [error, retry].compactMap { $0 }.joined(separator: " \u{B7} "), "", nil, false)
    case "informational":
      guard let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }

      return ("info.circle", oneLine(text, limit: 120), text, nil, false)
    case "local_command":
      guard let output = commandOutput(line["content"]?.string ?? ""), !output.isEmpty else { return nil }

      return ("terminal", oneLine(output, limit: 120), output, nil, false)
    case "pr-link":
      guard let number = line["prNumber"]?.int, let repository = line["prRepository"]?.string, let link = line["prUrl"]?.string.flatMap(URL.init(string:)) else { return nil }

      return ("arrow.triangle.pull", String(localized: .transcriptPullRequest(reference: "\(repository)#\(number)")), link.absoluteString, link, false)
    case "model_fallback", "model_consent_fallback", "model_refusal_fallback":
      guard let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }

      return ("exclamationmark.triangle.fill", warning(text), text, nil, true)
    case "model_refusal_no_fallback":
      let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard text.isEmpty else { return ("exclamationmark.triangle.fill", warning(text), text, nil, true) }

      return ("exclamationmark.triangle.fill", String(localized: .transcriptModelDeclined), "", nil, true)
    case "notification":
      guard let text = line["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
      guard ["error", "warning"].contains(line["color"]?.string) else { return ("bell", oneLine(text, limit: 120), text, nil, false) }

      return ("exclamationmark.triangle.fill", warning(text), text, nil, true)
    case "session_writes_lost":
      guard line["lost"]?.array?.contains(.string("transcript")) == true else { return nil }

      return ("externaldrive.badge.exclamationmark", String(localized: .transcriptWritesLost), "", nil, true)
    default:
      return nil
    }
  }

  /// A turn's items, then the blocks still streaming. An item's id is its place in the turn,
  /// so a streamed block keeps its id, and its text in the view, when its frame arrives.
  /// Text from a message in `limits` shows as a notice, text from one in `failed` as a warning, and a "no route" error from a message in
  /// `blocked` as a notice naming Local Network access.
  private func entries(turnId: String, items: [TurnItem], streaming: [StreamingMessage.Block], limits: Set<String>, failed: Set<String>, blocked: Set<String>, context: Context) -> [Entry] {
    var entries: [Entry] = []
    var retryId: String?

    for (index, item) in items.enumerated() {
      let id = "\(turnId)/\(index)"

      switch item.content {
      case .text(let text):
        guard !text.allSatisfy(\.isWhitespace) else { break }

        let uuid = item.messageId

        if blocked.contains(uuid), text.contains(/\((EHOSTUNREACH|EHOSTDOWN|ENETUNREACH|FailedToOpenSocket)\)/) {
          entries.append(.notice(id: id, symbol: "network.slash", text: String(localized: .transcriptLocalNetworkDenied), source: text, link: URL(string: localNetworkSettingsLink)))
          break
        }

        if failed.contains(uuid) {
          let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
          entries.append(.notice(id: id, symbol: "exclamationmark.triangle.fill", text: trimmed.split(whereSeparator: \.isNewline).joined(separator: " "), source: trimmed, link: nil, isWarning: true))
          break
        }

        entries.append(limits.contains(uuid) ? .limit(id: id, text: text) : .reply(id: id, text: text))
      case .thinking(let text):
        if !text.allSatisfy(\.isWhitespace) { entries.append(.thought(id: id, text: text)) }
      case .toolCall(let callId):
        guard let call = context.transcript.toolCall(callId) else { break }

        switch call.kind {
        case .wrapUp, .planUpdate:
          break
        case .question where call.status == .completed:
          entries.append(.question(id: callId, call: call))
        case .question:
          // A reply typed in the prompt reads as the user's message under the question it answered. Any other question has a row.
          guard let words = call.result?.text, words.hasPrefix(ownWordsPrefix) else {
            entries.append(.tool(id: callId, name: call.name, input: call.input, kind: call.kind, call: call))
            break
          }

          entries.append(.question(id: callId, call: call))
          let reply = String(words.dropFirst(ownWordsPrefix.count))
          entries.append(.prompt(id: "\(callId)/reply", text: reply, kind: PromptKind(reply), images: [], origin: nil, handback: nil))
        case .sentFile where call.status == .completed:
          entries.append(.sentFile(id: callId, call: call))
        case .review where call.status == .completed:
          entries.append(.review(id: callId, call: call))
        case .widget where call.status == .completed:
          entries.append(.widget(id: callId, call: call))
        default:
          entries.append(.tool(id: callId, name: call.name, input: call.input, kind: call.kind, call: call))
        }
      case .prompt(let blocks, let origin, let handback, let kind):
        // Of the task notices only a subagent's finishing shows; the others would split the calls around them.
        let images = thumbnails(blocks, id: id)
        guard !blocks.text.allSatisfy(\.isWhitespace) || !images.isEmpty, origin != "task_notification" || !messages(id: id, text: blocks.text, kind: kind, handback: handback, context: context).isEmpty else { break }

        entries.append(.prompt(id: id, text: blocks.text, kind: kind, images: images, paths: context.attachedPaths[item.messageId] ?? [], origin: origin, handback: handback))
      case .compaction(let trigger):
        entries.append(.compaction(id: id, trigger: trigger))
      case .notice(let type, let line):
        guard let notice = Self.notice(type, line) else { break }

        // A request retried several times reads as its last retry.
        if type == "api_error", case .notice(let lastId, _, _, _, _, _, _)? = entries.last, lastId == retryId { entries.removeLast() }

        if type == "api_error" { retryId = id }

        // While the CLI's switch to another model holds, its notice ends with a link that switches back.
        if let back = context.switchBack, back.itemId == item.id {
          entries.append(.notice(id: id, symbol: notice.symbol, text: notice.text, source: notice.source, link: URL(string: switchBackLink), action: back.title, isWarning: true))
          break
        }

        entries.append(.notice(id: id, symbol: notice.symbol, text: notice.text, source: notice.source, link: notice.link, isWarning: notice.isWarning))
      }
    }

    for (index, block) in streaming.enumerated() {
      let id = "\(turnId)/\(items.count + index)"

      switch block {
      case .text(let text):
        if !text.allSatisfy(\.isWhitespace) { entries.append(.reply(id: id, text: text)) }
      case .thinking(let text):
        if !text.allSatisfy(\.isWhitespace) { entries.append(.thought(id: id, text: text)) }
      case .toolUse(let callId, let name, let partialInput):
        // The input JSON rarely parses before the block ends, and the row needs none of it to say what is running.
        let input: JSONValue

        do {
          input = try JSONValue(parsing: Data(partialInput.utf8))
        } catch {
          input = [:]
        }

        let kind = ToolKind(name: name, input: input)
        guard kind != .wrapUp, kind != .planUpdate else { break }

        entries.append(.tool(id: callId, name: name, input: input, kind: kind, call: nil))
      case .other:
        break
      }
    }

    return entries
  }

  /// Folds runs of finished tool calls into groups and lays the entries out as elements, with the task list card after them.
  private func blocks(_ entries: [Entry], context: Context, groups: RunningGroups? = nil) -> BuiltTurn {
    var built = BuiltTurn()
    var index = 0
    var followsPrompt = false
    var liveStart: Int?

    while index < entries.count {
      let start = built.elements.count
      var end = index + 1

      if folds(entries[index], context: context) {
        while end < entries.count, folds(entries[end], context: context) { end += 1 }
      }

      let range = index..<end
      let run = entries[range]
      // Subagent messages fold only with calls; on their own each shows as its row.
      let hasCall = run.contains { if case .tool = $0 { true } else { false } }
      // While the turn runs, its last calls fold under what it is doing, as the desktop app shows them.
      let live = context.layout.isRunning && end == entries.count && hasCall ? context.layout.activity : nil

      for case .tool(let id, _, _, let kind, let call) in run {
        if context.agents[id] != nil { built.agentIds.append(id) }

        if call?.result == nil { built.openCallIds.append(id) }

        guard kind == .page, let call, let page = PageCard(id: id, call: call) else { continue }

        built.elements.append(TranscriptElement(id: "\(id)/page", kind: .page(page), spacing: 10))
      }

      for case .prompt(_, _, let kind, _, _, _, _) in run {
        for notice in kind.notices { built.noticeHandbacks[notice.taskId] = context.handedBack.contains(notice.taskId) }
      }

      if hasCall, run.count > 1 || live != nil {
        if live != nil { liveStart = built.elements.count }

        var reusable = groups

        // Only streamed tools can extend a committed group, and they are always at its end.
        if case .tool(_, _, _, _, nil) = entries[end - 1] { reusable = nil }

        if let cached = reusable?.entries[range], cached.activity == live {
          built.elements += cached.elements
        } else {
          let groupStart = built.elements.count
          group(run, live: live, into: &built.elements, context: context)
          reusable?.entries[range] = (live, Array(built.elements[groupStart...]))
        }

        built.showsActivity = live != nil
      } else {
        for entry in run { single(entry, into: &built, context: context) }
      }

      // A prompt taken mid-turn gets the room a turn's own prompt does.
      if followsPrompt, start < built.elements.count { built.elements[start].spacing = 34 }

      if case .prompt = entries[index], start < built.elements.count, case .prompt = built.elements[start].kind { followsPrompt = true } else { followsPrompt = false }

      index = end
    }

    // The task list follows what the turn has shown so far, above what it is doing now.
    if !context.layout.tasks.isEmpty { built.elements.insert(TranscriptElement(id: "tasks", kind: .tasks(context.layout.tasks)), at: liveStart ?? built.elements.count) }

    return built
  }

  /// A tool call folds into a group unless it waits on a permission card, which shows under its own row. So does a subagent's message.
  private func folds(_ entry: Entry, context: Context) -> Bool {
    if case .prompt(let id, let text, let kind, _, _, _, let handback) = entry { return !messages(id: id, text: text, kind: kind, handback: handback, context: context).isEmpty }

    guard case .tool(let id, _, _, _, _) = entry else { return false }

    return !context.pending.contains { $0.toolUseId == id }
  }

  /// Each `<details>` block as a link that opens or closes it: a disclosure triangle and its summary, then its body while open. A
  /// block whose tags sit in fenced or inline code is an example and stays as written.
  private func details(_ text: String, id: String) -> String {
    guard text.contains("<details>") else { return text }

    var code: [Range<String.Index>] = []
    var fence = MarkdownFence()
    var start = text.startIndex

    while start < text.endIndex {
      let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
      let line = text[start..<end]

      if fence.consume(line) == .prose {
        code += line.matches(of: /(`+).+?\1/).map(\.range)
      } else {
        code.append(start..<end)
      }

      start = end < text.endIndex ? text.index(after: end) : end
    }

    var number = 0
    return text.replacing(/(?s)<details>\s*(?:<summary>(.*?)<\/summary>)?(.*?)<\/details>/) { match in
      let opening = match.range.lowerBound..<text.index(match.range.lowerBound, offsetBy: "<details>".count)
      let closing = text.index(match.range.upperBound, offsetBy: -"</details>".count)..<match.range.upperBound
      guard !code.contains(where: { $0.overlaps(opening) || $0.overlaps(closing) }) else { return String(match.0) }

      let detailsId = "\(id)/details\(number)"
      let isOpen = toggled.contains(detailsId)
      let summary = match.1.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "\u{2026}"
      let link = "[\(isOpen ? "\u{25BE}" : "\u{25B8}") \(summary)](\(toggleScheme):\(detailsId))"
      number += 1
      return isOpen ? "\(link)\n\n\(match.2.trimmingCharacters(in: .whitespacesAndNewlines))" : link
    }
  }

  private func reply(_ text: String, id: String, runs: [ShellRun]) -> [TranscriptElement] {
    var elements: [TranscriptElement] = []
    var rest = text[...]
    var pieces = 0

    // A reply splits after each code block a command was run from, with the command's output between the halves.
    for block in runs.isEmpty ? [] : fencedBlocks(text) {
      let blockRuns = runs.filter { $0.command == block.code }
      guard !blockRuns.isEmpty else { continue }

      let piece = text[rest.startIndex..<block.end].trimmingCharacters(in: .whitespacesAndNewlines)

      if !piece.isEmpty { elements.append(TranscriptElement(id: pieces == 0 ? id : "\(id)/\(pieces)", kind: .reply(piece))) }

      // Each run of the command shows its own output, in the order they ran.
      for (number, run) in blockRuns.enumerated() {
        elements.append(TranscriptElement(id: number == 0 ? "\(id)/run\(pieces)" : "\(id)/run\(pieces)-\(number)", kind: .shell(command: nil, output: run.output), spacing: 6))
      }

      rest = text[block.end...]
      pieces += 1
    }

    let piece = rest.trimmingCharacters(in: .whitespacesAndNewlines)
    let pieceId = pieces == 0 ? id : "\(id)/\(pieces)"

    if !piece.isEmpty { elements.append(TranscriptElement(id: pieceId, kind: .reply(details(piece, id: pieceId)), source: piece)) }

    return elements
  }

  func single(_ entry: Entry, into built: inout BuiltTurn, context: Context) {
    switch entry {
    case .reply(let id, let text):
      let build = { reply(text, id: id, runs: context.layout.runs) }
      built.elements += context.layout.isRunning ? runningProse.elements(id: id, source: .reply(text), build: build) : build()
    case .thought(let id, let text):
      let build = { [TranscriptElement(id: id, kind: .thought(text.trimmingCharacters(in: .whitespacesAndNewlines)))] }
      built.elements += context.layout.isRunning ? runningProse.elements(id: id, source: .thought(text), build: build) : build()

    case .prompt(let id, let text, let promptKind, let images, let paths, let origin, let handback):
      let messages = messages(id: id, text: text, kind: promptKind, handback: handback, context: context)

      for message in messages {
        built.elements.append(TranscriptElement(id: message.row.id, kind: .tool(message.row)))

        if message.row.isExpanded { built.elements.append(TranscriptElement(id: "\(message.row.id)/detail", kind: .detail(message.detail), spacing: 8)) }
      }

      guard messages.isEmpty else { return }

      guard let kind = promptElement(text, kind: promptKind, images: images, paths: paths, origin: origin, id: id, folder: context.folder) else { break }

      var isBubble = false

      if case .prompt = kind { isBubble = true }

      built.elements.append(TranscriptElement(id: id, kind: kind, spacing: isBubble ? 22 : 18))
    case .compaction(let id, let trigger):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: "arrow.down.right.and.arrow.up.left", text: String(localized: trigger == "auto" ? .transcriptCompactedAutomatically : .transcriptCompacted), source: "")))
    case .limit(let id, let text):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: "hourglass", text: text.trimmingCharacters(in: .whitespacesAndNewlines), source: "")))
    case .notice(let id, let symbol, let text, let source, let link, let action, let isWarning):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: symbol, text: text, source: source, link: link, action: action, isWarning: isWarning)))
    case .question(let id, let call):
      question(id: id, call: call, into: &built, context: context)
    case .review(let id, let call):
      review(id: id, call: call, into: &built, context: context)
    case .widget(let id, let call):
      let title = (call.input["title"]?.string ?? "").replacingOccurrences(of: "_", with: " ")
      built.elements.append(TranscriptElement(id: "\(id)/widget", kind: .widget(Widget(id: id, title: title, code: call.input["widget_code"]?.string ?? ""))))
    case .sentFile(let id, let call):
      if scope == .conversation, let caption = call.input["caption"]?.string, !caption.allSatisfy(\.isWhitespace) { built.elements.append(TranscriptElement(id: "\(id)/caption", kind: .reply(caption))) }

      for (index, file) in SentFileShowing.files(of: call, in: context.folder).enumerated() {
        let sent = SentFile(id: "\(id)/\(index)", path: file.url.path)

        switch file.showing {
        case .inline:
          built.elements.append(TranscriptElement(id: sent.id, kind: .image(sent), spacing: 8))
        case .card:
          built.elements.append(TranscriptElement(id: sent.id, kind: .file(sent), spacing: 8))
        case .viewer:
          var row = row(id: sent.id, name: call.name, input: call.input, kind: call.kind, call: call, context: context)
          row.verb = "Sent"
          row.target = file.url.lastPathComponent
          row.copy = CopySource(title: String(localized: .transcriptCopyPath), text: sent.path)
          row.file = sent.path
          row.opens = false
          row.isExpanded = false
          row.tooltip = sent.path
          built.elements.append(TranscriptElement(id: row.id, kind: .tool(row)))
        }
      }
    case .tool(let id, let name, let input, let kind, let call):
      var row = row(id: id, name: name, input: input, kind: kind, call: call, context: context)

      // A finished command on its own with no description reads as a summary; its text is in the tooltip and the detail.
      if kind == .shell, row.verb == toolPhrase(for: name).past, !row.target.isEmpty {
        row.verb = String(localized: .transcriptRanACommand)
        row.target = ""
      }

      built.elements.append(TranscriptElement(id: id, kind: .tool(row)))

      for request in context.pending where request.toolUseId == id {
        built.elements.append(TranscriptElement(id: "permission/\(request.requestId)", kind: .permission(requestId: request.requestId), spacing: 8))
        built.placed.insert(request.requestId)
      }

      guard row.isExpanded else { return }

      let detail = toolDetail(id: id, name: name, input: input, kind: kind, call: call)

      if !detail.isEmpty { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail(detail), spacing: 8)) }
    }
  }

  /// "2:14 PM · 1m 52s", with "Stopped" after a turn the user interrupted, which the CLI marks with a user message of its own.
  private func footer(for turn: Turn, in transcript: Transcript) -> String? {
    guard let startedAt = turn.startedAt else { return nil }

    let wasStopped = transcript.messages[turn.messageRange].contains { message in
      guard case .user(let user) = message.kind else { return false }

      return EnglishMarkers.isInterruption(user.content.text)
    }

    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()

    // "2:14 PM" today, "Nov 20, 2:14 PM" for an earlier day, with the year once it differs.
    if !calendar.isDateInToday(startedAt) { style = style.month(.abbreviated).day() }

    if !calendar.isDate(startedAt, equalTo: .now, toGranularity: .year) { style = style.year() }

    return [startedAt.formatted(style), turn.duration.map(durationText), wasStopped ? String(localized: .transcriptStopped) : nil].compactMap { $0 }.joined(separator: " \u{B7} ")
  }

  /// "0.4s" under ten seconds, "1m 52s" above.
  func durationText(_ duration: Duration) -> String {
    if duration < .seconds(10) { return duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(locale)) }

    return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow).locale(locale))
  }
}
