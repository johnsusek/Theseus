import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Builds each turn of the whole conversation: its prompt, replies, rows and groups of calls, cards and footer.
struct ConversationBuilder: TurnBuilding {
  var level = TranscriptLevel.normal
  var toggled: Set<String> = []
  var unfolded: Set<String> = []
  /// Next-step cards the user closed, which show as an earlier turn's question row.
  var dismissed: Set<String> = []
  let calendar: Calendar
  let locale: Locale
  let calls = CallCache()
  let runningProse = RunningProseCache()
  let startsAtLatestTurns = true
  let groupsCalls = true
  let diffContext: Int? = nil

  init(calendar: Calendar, locale: Locale) {
    self.calendar = calendar
    self.locale = locale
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

  /// A next-step card's id closes it; any other id opens or closes a row.
  mutating func toggle(_ id: String) {
    guard id.hasSuffix("/next") else { return toggleRow(id) }

    dismissed.formSymmetricDifference([id])
  }

  func fileIndex(of transcript: Transcript, folder: URL?) -> ActivityFileCache.Index { ActivityFileCache.Index() }

  func discardCache() {
    calls.rows = [:]
    calls.details = [:]
    runningProse.prepare(nil)
  }

  func tailElements(for input: TranscriptInput, tail: TranscriptBuilder.Tail) -> [TranscriptElement] {
    guard tail.reachesEnd else { return [] }

    var context = tail.context
    var elements: [TranscriptElement] = []
    var placed = tail.placed
    var showsActivity = false

    if let turn = tail.running {
      let promptExpanded = unfolded.contains("\(turn.id)/prompt")
      let opening = tail.promptExpanded == promptExpanded ? tail.opening : opening(of: turn, context: context)
      let built = buildTurn(turn, opening: opening, streaming: input.streaming, context: context, groups: tail.groups)
      elements += built.elements
      placed.formUnion(built.placed)
      showsActivity = built.showsActivity
    } else if input.streaming.isEmpty {
      runningProse.prepare(nil)
    }

    // Stream events can outrun the frame that opens their turn.
    if tail.running == nil, input.isLive, !input.streaming.isEmpty {
      context.layout = TurnLayout(isRunning: true)
      elements += buildStream(input.streaming, context: context)
    }

    let activity = showsActivity ? nil : input.activity.map { TranscriptElement(id: "activity", kind: .activity(text: $0.text, since: $0.since)) }

    if let activity, tail.isQueuedBehind { elements.append(activity) }

    for prompt in input.sent {
      if let run = ShellRun(prompt: prompt.text) {
        elements.append(TranscriptElement(id: "sent/\(prompt.uuid)", kind: .shell(command: run.command, output: run.output), spacing: 22))
        continue
      }

      let images = prompt.attachments.compactMap { attachment in attachment.imageData.map { Thumbnail(id: "sent/\(attachment.id)", data: $0) } }
      let files = prompt.attachments.compactMap { $0.content == .path ? $0.url : nil }
      // Pasted text shows before the typed text, as the CLI's echo joins the blocks.
      let pasted = prompt.attachments.compactMap(\.pastedText)
      let text = (pasted + [prompt.text]).filter { !$0.isEmpty }.joined(separator: "\n")
      let source = (pasted + [PromptAttachment.text(prompt.text, paths: PromptAttachment.paths(of: prompt.attachments, base: input.folder))]).filter { !$0.isEmpty }.joined(separator: "\n")
      elements.append(TranscriptElement(id: "sent/\(prompt.uuid)", kind: .prompt(text, images: images, files: files, source: source, isExpanded: unfolded.contains("sent/\(prompt.uuid)")), spacing: 22))
    }

    if tail.isQueuedBehind, !input.sent.isEmpty { elements.append(TranscriptElement(id: "sendNow", kind: .sendNow, spacing: 6)) }

    if let activity, !tail.isQueuedBehind { elements.append(activity) }

    if tail.working > 0 { elements.append(TranscriptElement(id: "working", kind: .status(subagentsWorking(tail.working)), spacing: 30)) }

    // A subagent's request has no row on the main thread, so its card goes last.
    for request in input.pending where !placed.contains(request.requestId) {
      elements.append(TranscriptElement(id: "permission/\(request.requestId)", kind: .permission(requestId: request.requestId)))
    }

    return elements
  }
}
