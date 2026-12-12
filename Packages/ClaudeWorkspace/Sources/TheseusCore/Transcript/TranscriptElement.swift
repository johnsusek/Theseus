import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// One tool call as a sentence.
public struct ToolRow: Equatable {
  public enum State: Equatable {
    /// `stopped` is a call that got no result before its turn ended. `failed` ran and reported an error; `notDone` never did its
    /// work, because it was denied or its tool refused it, and its verb says so.
    case running, waiting, completed, failed, notDone, stopped
  }

  /// The tool call's id, which a click toggles.
  public var id: String
  public var verb: String
  public var target: String
  /// Gray text after the target: an agent's type and usage, and the duration in an Everything transcript.
  public var note = ""
  public var added = 0
  public var removed = 0
  public var state = State.completed
  public var isExpanded = false
  /// An agent's row opens nothing in place; a click shows its subagent's conversation. A row with a `file` and nothing to open
  /// shows that file in the Viewer when clicked.
  public var opens = true
  /// The Agent call whose subagent a click shows.
  public var agent: String?
  public var tooltip = ""
  public var copy: CopySource?
  /// The file the row's call showed the user, which the row's menu shows again in the Viewer.
  public var file: String?
  /// Images the call returned, drawn small at the row's right edge.
  public var thumbnails: [Thumbnail] = []

  public init(id: String, verb: String, target: String, note: String = "", added: Int = 0, removed: Int = 0, state: State = State.completed, isExpanded: Bool = false, opens: Bool = true, agent: String? = nil, tooltip: String = "", copy: CopySource? = nil, file: String? = nil, thumbnails: [Thumbnail] = []) {
    self.id = id
    self.verb = verb
    self.target = target
    self.note = note
    self.added = added
    self.removed = removed
    self.state = state
    self.isExpanded = isExpanded
    self.opens = opens
    self.agent = agent
    self.tooltip = tooltip
    self.copy = copy
    self.file = file
    self.thumbnails = thumbnails
  }
}

/// An image a tool call returned. Two are the same when their ids are, so comparing rows never compares image bytes.
public struct Thumbnail: Equatable {
  public var id: String
  public var data: Data

  public static func == (lhs: Thumbnail, rhs: Thumbnail) -> Bool { lhs.id == rhs.id }

  public init(id: String, data: Data) {
    self.id = id
    self.data = data
  }
}

/// A run of finished tool calls as one sentence.
public struct GroupRow: Equatable {
  public var id: String
  public var summary: String
  /// The file a summary names at its end, "read quit-s.png", drawn as a row's target rather than gray.
  public var file = ""
  public var added = 0
  public var removed = 0
  public var isExpanded = false
  /// The running turn's last run of calls reads as what the turn is doing, with its timer, until the turn moves on.
  public var activity: Activity?
  public var thumbnails: [Thumbnail] = []

  public init(id: String, summary: String, file: String = "", added: Int = 0, removed: Int = 0, isExpanded: Bool = false, activity: Activity? = nil, thumbnails: [Thumbnail] = []) {
    self.id = id
    self.summary = summary
    self.file = file
    self.added = added
    self.removed = removed
    self.isExpanded = isExpanded
    self.activity = activity
    self.thumbnails = thumbnails
  }
}

/// A command the user ran from the desktop app, which records it as a prompt of its own: `<bash-input>` with its output. A command
/// run remotely records only its output and `<bash-exit-code>`.
public struct ShellRun: Equatable {
  public var command: String?
  public var output: String

  public init?(prompt: String?) {
    guard let prompt, prompt.hasPrefix("<bash-input>") || prompt.hasPrefix("<bash-stdout>") else { return nil }
    guard let match = prompt.firstMatch(of: /^(?:<bash-input>([\s\S]*?)<\/bash-input>)?(?:<bash-stdout>([\s\S]*?)<\/bash-stdout>)?(?:<bash-stderr>([\s\S]*?)<\/bash-stderr>)?(?:<bash-exit-code>(\d+)<\/bash-exit-code>)?/) else { return nil }

    let entities = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
    command = match.1.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    let failed = match.4.flatMap { Int($0) }.flatMap { $0 == 0 ? nil : "Exit code \($0)" }
    output = ([match.2, match.3].compactMap { $0 }.map { stream in
      entities.reduce(String(stream).unwrappingOutput) { $0.replacingOccurrences(of: $1.0, with: $1.1) }.trimmingCharacters(in: .whitespacesAndNewlines)
    } + [failed].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

/// What a context menu's Copy item puts on the pasteboard.
public struct CopySource: Equatable {
  public let title: String
  public let text: String

  public init(title: String, text: String) {
    self.title = title
    self.text = text
  }
}

/// A piece of what an expanded tool row shows under it.
public enum DetailBlock: Equatable {
  case command(String)
  /// Monospaced lines, colored as `language`.
  case output(String, language: String? = nil)
  /// Patch lines, each starting with a space, `+` or `-`, under the name of the `file` they change and colored as its language.
  case diff([String], file: String? = nil)
  /// Markdown, for an agent's report.
  case report(String)
  /// A line that shows the rest of a capped output when clicked.
  case more(id: String, hidden: Int)
  case less(id: String)
  case note(String)
}

/// Where a row or its detail sits in an expanded group's bordered list.
public struct BoxSlot: Equatable {
  public var isFirst = false
  public var isLast = false

  public init(isFirst: Bool = false, isLast: Bool = false) {
    self.isFirst = isFirst
    self.isLast = isLast
  }
}

/// One piece of the transcript. The text view holds each element's text in order,
/// and replaces only the elements that changed.
public struct TranscriptElement: Equatable, Identifiable {
  public enum Kind: Equatable {
    /// A prompt's text, the images pasted into it and the other files attached to it. With files, `source` is the prompt as it was
    /// sent, their paths on a line ahead of the text. A long one shows only its start until it is expanded.
    case prompt(String, images: [Thumbnail], files: [URL] = [], source: String? = nil, isExpanded: Bool = false)
    /// A turn something other than a person started, or a line about the conversation itself, such as its compaction, with no `source`.
    case notice(symbol: String, text: String, source: String, link: URL? = nil)
    /// Markdown.
    case reply(String)
    /// A thinking block's text, which reads as prose like a reply.
    case thought(String)
    /// What the running turn is doing, and when it started.
    case activity(text: String, since: Date)
    case tool(ToolRow)
    case group(GroupRow)
    case detail([DetailBlock])
    /// A command the user ran, or only its output when it sits under the reply's code block it came from.
    case shell(command: String?, output: String)
    /// AskUserQuestion's questions with the answers picked, in a bordered box.
    case question([AnsweredQuestion])
    /// An image SendUserFile showed the user, drawn large.
    case image(SentFile)
    /// A file SendUserFile attached, as a card that drags out and opens like a file in the Finder.
    case file(SentFile)
    /// ReportFindings' findings in a bordered card.
    case review(ReviewCard)
    /// A page `preview_start` opened, with a button that shows it in the Viewer.
    case page(PageCard)
    /// HTML or SVG the model showed with `show_widget`, drawn live in the transcript.
    case widget(Widget)
    /// An earlier turn's next-step question, which opens to show its recap.
    case ask(String, isExpanded: Bool)
    case tasks([PlanStep])
    /// A gray line under the transcript, "2 subagents working", while agents run on after their turn.
    case status(String)
    case permission(requestId: String)
    case nextStep(NextStep)
    case footer(TurnFooter)
    /// Under the prompts queued behind the running turn: a button that stops the turn so they run now.
    case sendNow
  }

  public let id: String
  public var kind: Kind
  /// The turn the element belongs to. Sent prompts, the activity line and unplaced requests have none.
  public var turn: Int?
  /// Points of space above.
  public var spacing = 18.0
  public var box: BoxSlot?
  /// A reply's markdown as Claude wrote it, which Copy Reply takes because the text shown has links in place of its `<details>` blocks.
  public var source: String?

  public init(id: String, kind: Kind, turn: Int? = nil, spacing: Double = 18.0, box: BoxSlot? = nil, source: String? = nil) {
    self.id = id
    self.kind = kind
    self.turn = turn
    self.spacing = spacing
    self.box = box
    self.source = source
  }
}

/// A row of the task list card: a step of the desktop app's `update_plan` list, or a task from the CLI's task list.
public struct PlanStep: Equatable {
  public enum State: Equatable {
    /// `waiting` is a step whose turn ended while agents it started still run.
    case done, running, waiting, pending
  }

  public var title: String
  public var state: State
  /// "2 subagents working" under a waiting step.
  public var note: String?
  /// The session the step was handed to, by its short name, and whether it is still working.
  public var session: (name: String, isWorking: Bool)?

  public static func == (lhs: PlanStep, rhs: PlanStep) -> Bool {
    lhs.title == rhs.title && lhs.state == rhs.state && lhs.note == rhs.note && lhs.session?.name == rhs.session?.name && lhs.session?.isWorking == rhs.session?.isWorking
  }
}

public struct AnsweredQuestion: Equatable {
  public var question: String
  public var answer: String?
}

/// A file SendUserFile sent the user, by its path.
public struct SentFile: Equatable {
  public var id: String
  public var path: String
}

/// A page `preview_start` opened: its address and the picture of it the call returned.
public struct PageCard: Equatable {
  public var address: String
  public var thumbnail: Thumbnail?

  /// The site, or a file's name.
  public var place: String {
    guard let url = URL(string: address) else { return address }

    return url.isFileURL ? url.lastPathComponent : [url.host(), url.port.map(String.init)].compactMap(\.self).joined(separator: ":")
  }
}

extension PageCard {
  /// Nil for a call that loaded no page. The call names the page it loaded in its result's `_meta`.
  public init?(id: String, call: ToolCall) {
    guard call.status == .completed, let address = call.meta?[pageAddressKey]?.string else { return nil }

    self.address = address

    for case .image(.base64(let data, _)) in call.result ?? [] { thumbnail = thumbnail ?? Thumbnail(id: "\(id)/page", data: data) }
  }
}

/// The `_meta` key under which `preview_start` returns the address of the page it loaded.
public let pageAddressKey = "theseus/address"

/// What `show_widget` showed: an HTML fragment or an SVG, by its call's id.
public struct Widget: Equatable {
  public var id: String
  public var title: String
  public var code: String
}

/// A code review's findings: "High effort, 6 findings", then each finding, grouped by file in the order the files first come up.
public struct ReviewCard: Equatable {
  public var heading: String
  public var findings: [ReviewFinding]

  public init(heading: String, findings: [ReviewFinding]) {
    self.heading = heading
    self.findings = findings
  }
}

public struct ReviewFinding: Equatable {
  public var id: String
  public var file: String
  public var title: String
  /// The finding in full, which shows while it is open.
  public var detail: String
  public var severity: String?
  /// What was done about it, from this report or a later one: `fixed`, `skipped` or `no_change_needed`.
  public var outcome: String?
  public var isExpanded = false

  public init(id: String, file: String, title: String, detail: String, severity: String? = nil, outcome: String? = nil, isExpanded: Bool = false) {
    self.id = id
    self.file = file
    self.title = title
    self.detail = detail
    self.severity = severity
    self.outcome = outcome
    self.isExpanded = isExpanded
  }
}

/// Under a finished turn, shown while the pointer is over the turn: "2:14 PM · 1m 52s", and the turn's replies for its Copy button.
public struct TurnFooter: Equatable {
  public var text: String
  public var replies: String
}

/// How a background subagent's notice reads for each status that ends it, and its phrase in `ToolPhrases`.
private let agentEndings = [
  "completed": (verb: "Background subagent completed", name: "SubagentFinished"),
  "failed": (verb: "Background subagent failed", name: "SubagentFailed"),
  "killed": (verb: "Background subagent stopped", name: "SubagentStopped")
]

/// The model's `wrap_up` call, which the transcript draws as a card under its turn instead of a tool row.
public let wrapUpToolName = "mcp__theseus__wrap_up"

/// The tool that opens a page for the user in the Viewer, which gets a card above the calls it ran with.
public let previewToolName = "mcp__Claude_Browser__preview_start"

/// The desktop app's tool that draws HTML or SVG in the conversation, which the transcript draws in place of its row.
public let widgetToolName = "mcp__visualize__show_widget"
/// How Theseus refuses a form of several questions when the user types a reply in the prompt instead, ahead of their words.
public let ownWordsPrefix = "The user answered in their own words instead of picking options: "

/// The desktop app's own turn tools, in sessions it ran: its `wrap_up` reads as a card like Theseus's, and its task list call has no row.
/// An earlier turn's `wrap_up` leaves its question as a row.
private let wrapUpToolNames: Set = [wrapUpToolName, "mcp__ccd_turn__wrap_up"]
private let planToolName = "mcp__ccd_turn__update_plan"
private let unshownToolNames = wrapUpToolNames.union([planToolName])

/// The last turn's recap, with a question and reply buttons. It goes away once anything is sent, as the desktop app's does.
public struct NextStep: Equatable {
  public var recap: String
  public var ask: String?
  public var actions: [String]

  public init(input: JSONValue) {
    recap = input["recap"]?.string ?? ""
    ask = input["ask"]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    // The desktop app's actions are objects with a label, or with one of its own actions, which a button sends by name.
    // Archiving and starting a session are not replies, so they get no button.
    actions = Array((input["actions"]?.array ?? []).compactMap { $0.string ?? $0["label"]?.string ?? $0["action"]?.string.flatMap { appActions[$0] } }.prefix(2))
  }
}

/// The desktop app's `wrap_up` actions that a reply can carry out, by the label its buttons show.
private let appActions = ["commit": "Commit changes", "create_pr": "Create PR", "merge": "Merge PR", "fix_ci": "Fix CI", "address_comments": "Address comments", "resolve_conflicts": "Resolve conflicts", "verify": "Verify"]

/// A permission prompt waiting for an answer.
public struct PendingRequest: Equatable {
  public var requestId: String
  public var toolUseId: String?

  public init(requestId: String, toolUseId: String? = nil) {
    self.requestId = requestId
    self.toolUseId = toolUseId
  }
}

/// A prompt the app sent that the CLI has not echoed back yet. The echo carries the same uuid.
public struct SentPrompt: Equatable {
  public var uuid: String
  public var text: String
  public var attachments: [PromptAttachment] = []

  public init(uuid: String, text: String, attachments: [PromptAttachment] = []) {
    self.uuid = uuid
    self.text = text
    self.attachments = attachments
  }
}

public struct TranscriptInput {
  public var transcript = Transcript()
  public var streaming: [StreamingMessage.Block] = []
  public var tasks: [TaskItem] = []
  public var pending: [PendingRequest] = []
  /// A process is attached, so the last turn can still be running.
  public var isLive = false
  /// Shown after everything else until their echo arrives, so a prompt appears when it is sent, also one queued behind a running turn.
  public var sent: [SentPrompt] = []
  /// Shown under the running turn while the session is busy.
  public var activity: Activity?
  /// The folder a prompt's attached files are named relative to.
  public var folder: URL?
  /// The paths on the first line of each prompt sent with attached files, by the uuid the prompt was sent under.
  public var attachedPaths: [String: [String]] = [:]

  public init(transcript: Transcript = Transcript(), streaming: [StreamingMessage.Block] = [], tasks: [TaskItem] = [], pending: [PendingRequest] = [], isLive: Bool = false, sent: [SentPrompt] = [], activity: Activity? = nil, folder: URL? = nil, attachedPaths: [String: [String]] = [:]) {
    self.transcript = transcript
    self.streaming = streaming
    self.tasks = tasks
    self.pending = pending
    self.isLive = isLive
    self.sent = sent
    self.activity = activity
    self.folder = folder
    self.attachedPaths = attachedPaths
  }
}

public struct Activity: Equatable {
  public var text: String
  public var since: Date

  public init(text: String, since: Date) {
    self.text = text
    self.since = since
  }
}

/// How much of each turn's tool calls a transcript opens: Verbose opens every row that has rows of its own, Everything opens every row and shows durations.
public enum TranscriptLevel: Int {
  case normal, verbose, everything
}

/// Turns a transcript into elements. Finished turns are kept between calls, so a streaming reply rebuilds only the last turn.
public struct TranscriptBuilder {
  /// Changing it forgets the rows the user opened or closed.
  public var level = TranscriptLevel.normal {
    didSet {
      toggled = []
      cache = [:]
    }
  }
  /// Rows and groups the user opened or closed against what the level shows, and the prompts' `<details>` blocks and recaps they opened.
  public var toggled: Set<String> = [] { didSet { cache = [:] } }
  /// Tool calls whose capped output is shown in full, and long prompts shown in full.
  public var unfolded: Set<String> = [] { didSet { cache = [:] } }
  /// Next-step cards the user closed, which show as an earlier turn's question row.
  public var dismissed: Set<String> = [] { didSet { cache = [:] } }
  public var calendar = Calendar.current
  public var locale = Locale.current

  private var cache: [Int: CachedTurn] = [:]
  private var tail: Tail?

  public mutating func discardCache() {
    cache = [:]
    tail = nil
  }
  private static let cappedLines = 16
  private static let mostLines = 2000

  private struct AgentState: Equatable {
    var status: ClaudeTask.Status
    /// A background agent runs on only while the session's process does.
    var isLive: Bool
    var usage: ClaudeTask.Usage?
    var summary: String?
  }

  private struct TurnKey: Equatable {
    var range: Range<Int>
    /// Tells a turn from one with the same number in another conversation shown by the same builder.
    var lastItemId: String?
    var status: Turn.Status
    var isRunning: Bool
    var isLatest: Bool
    /// The task list card the turn ends with, only ever on the last turn.
    var tasks: [PlanStep]
    var pending: [PendingRequest]
    /// A footer names the day unless it is today.
    var today: Date
    var activity: Activity?
    /// Commands run from this turn's code blocks, shown under them.
    var runs: [ShellRun]
    /// The turn opens with a command shown under an earlier turn's code block, so it shows no prompt.
    var isAttached: Bool
    /// The next turn is a command run from this turn's code block, which answers its next-step question.
    var isFollowedByRun: Bool
    /// The next turn shows no prompt, so it reads as more of this one, and this one leaves the footer to it.
    var continuesInNext: Bool
    var outcomes: [String: String]
    /// The permission mode the turn was sent in, when it differs from the turn before.
    var switchedMode: PermissionMode?
  }

  private struct CachedTurn {
    var key: TurnKey
    var agents: [AgentState?]
    var built: BuiltTurn
  }

  private struct BuiltTurn {
    var elements: [TranscriptElement] = []
    /// Requests shown under their tool call.
    var placed: Set<String> = []
    var agentIds: [String] = []
    /// Calls with no result yet. One can still arrive after the turn's own frames have stopped.
    var openCallIds: [String] = []
    /// The turn's last group shows the activity, so the activity line is left out.
    var showsActivity = false
  }

  private enum Entry {
    case reply(id: String, text: String)
    case thought(id: String, text: String)
    case prompt(id: String, text: String, images: [Thumbnail], paths: [String] = [], origin: String?, handback: Handback?)
    /// The CLI compacted the conversation here, on its own when `trigger` is `auto`.
    case compaction(id: String, trigger: String?)
    /// The CLI's own message that a usage limit stopped the turn.
    case limit(id: String, text: String)
    /// A line the CLI wrote for the user, as `notice(_:_:)` words it.
    case notice(id: String, symbol: String, text: String, source: String, link: URL?)
    case tool(id: String, name: String, input: JSONValue, call: ToolCall?)
    /// An answered AskUserQuestion.
    case question(id: String, call: ToolCall)
    /// A finished SendUserFile.
    case sentFile(id: String, call: ToolCall)
    /// A finished ReportFindings.
    case review(id: String, call: ToolCall)
    /// A finished `show_widget`.
    case widget(id: String, call: ToolCall)
  }

  private struct Context {
    var transcript: Transcript
    var pending: [PendingRequest]
    var agents: [String: ClaudeTask]
    var folder: URL?
    var attachedPaths: [String: [String]] = [:]
    /// The turn being built can still get results for its calls.
    var isRunning = false
    /// The session's process runs, so its background agents can too.
    var isLive = false
    /// The turn being built is the last one, finished, with nothing sent after it.
    var isLatest = false
    var activity: Activity?
    var runs: [ShellRun] = []
    /// What later reports said was done about findings, by `findingKey`.
    var outcomes: [String: String] = [:]
    /// The task ids of subagents whose report came back as a message of its own.
    var handedBack: Set<String> = []
  }

  private struct Tail {
    var prefixCount: Int
    var running: (Turn, TurnKey)?
    var context: Context
    var placed: Set<String>
    var showsActivity: Bool
    var isQueuedBehind: Bool
    var working: Int
  }

  /// Opens or closes a row or group, or shows or hides the rest of a capped output or a long prompt.
  public mutating func toggle(_ id: String) {
    if id.hasSuffix("/more") {
      unfolded.formSymmetricDifference([String(id.dropLast(5))])
    } else {
      toggled.formSymmetricDifference([id])
    }
  }

  /// A row with rows of its own opens from Verbose up, any other row only at Everything, and a click flips either.
  private func isOpen(_ id: String, hasRows: Bool = false) -> Bool {
    let opensAtLevel = level == .everything || (hasRows && level == .verbose)
    return opensAtLevel != toggled.contains(id)
  }

  public mutating func elements(for input: TranscriptInput) -> [TranscriptElement] {
    let turns = input.transcript.turns
    var context = Context(transcript: input.transcript, pending: input.pending, agents: Dictionary(input.transcript.tasks.map { ($0.id, $0) }) { first, _ in first }, folder: input.folder, attachedPaths: input.attachedPaths)
    context.handedBack = Set(turns.flatMap { turn in
      [turn.handback?.agentId] + turn.items.map { item in
        if case .prompt(_, _, let handback) = item.content { handback?.agentId } else { nil }
      }
    }.compactMap { $0 })
    context.isLive = input.isLive
    let today = calendar.startOfDay(for: .now)
    var elements: [TranscriptElement] = []
    var placed: Set<String> = []
    var running: (Turn, TurnKey)?
    var showsActivity = false
    var runs: [Int: [ShellRun]] = [:]
    var attached: Set<Int> = []
    var replied: Turn?

    // A report of what was done about a review's findings also marks them in the review's own card.
    for call in context.transcript.toolCalls where call.name == "ReportFindings" {
      for finding in call.input["findings"]?.array ?? [] {
        if let outcome = finding["outcome"]?.string { context.outcomes[findingKey(finding)] = outcome }
      }
    }

    // A command run from a code block goes under that block in the turn before it, as the desktop app shows it.
    for turn in turns {
      guard let run = ShellRun(prompt: turn.prompt?.text) else {
        replied = turn
        continue
      }

      // Claude can carry on after the command, and its reply can hold the next command.
      defer { if !turn.items.isEmpty { replied = turn } }

      let hasBlock = replied?.items.contains { item in
        guard case .text(let text) = item.content else { return false }

        return fencedBlocks(text).contains { $0.code == run.command }
      }

      guard let replied, hasBlock == true else { continue }

      runs[replied.id, default: []].append(run)
      attached.insert(turn.id)
    }

    let plan = plan(input.transcript)
    let isLastRunning = input.isLive && turns.last?.status == .running
    let lastPlans = turns.last?.toolCallIds.contains { input.transcript.toolCall($0)?.name == planToolName } == true
    let card = cardSteps(plan, tasks: input.tasks, isRunning: isLastRunning, hasPlanned: lastPlans, agents: context.agents)
    var mode: PermissionMode?

    for (index, turn) in turns.enumerated() {
      let isRunning = index == turns.count - 1 && isLastRunning
      // A running turn counts too: the wrap-up call comes before the closing message, and its card should show from the start.
      let isLatest = index == turns.count - 1 && input.sent.isEmpty
      let next = index + 1 < turns.count ? turns[index + 1] : nil
      let isFollowedByRun = next.map { attached.contains($0.id) } ?? false
      // A subagent's hand-back, and a note the desktop app adds about the sessions this one started, read as more of the turn before it too.
      let continuesInNext = isFollowedByRun || next?.origin == "task_notification" || next?.origin == "host_synthetic" || next?.handback != nil
      var switchedMode: PermissionMode?

      if let previous = mode, let current = turn.permissionMode, current != previous { switchedMode = current }

      mode = turn.permissionMode ?? mode
      let key = TurnKey(range: turn.messageRange, lastItemId: turn.items.last?.id, status: turn.status, isRunning: isRunning, isLatest: isLatest, tasks: index == turns.count - 1 ? card : [], pending: input.pending, today: today, activity: isRunning ? input.activity : nil, runs: runs[turn.id] ?? [], isAttached: attached.contains(turn.id), isFollowedByRun: isFollowedByRun, continuesInNext: continuesInNext, outcomes: context.outcomes, switchedMode: switchedMode)
      var built: BuiltTurn

      context.isRunning = isRunning
      context.isLatest = isLatest
      context.activity = key.activity
      context.runs = key.runs
      if isRunning {
        running = (turn, key)
        break
      }

      if let cached = cache[turn.id], cached.key == key, isCurrent(cached, context: context) {
        built = cached.built
      } else {
        built = build(turn, key: key, streaming: [], context: context)
        cache[turn.id] = CachedTurn(key: key, agents: built.agentIds.map { agentState(context.agents[$0], isLive: context.isLive) }, built: built)
      }

      elements += built.elements
      placed.formUnion(built.placed)
      showsActivity = showsActivity || built.showsActivity
    }

    // Agents still running after their turn, other than those the task list card counts under its step.
    let shownInCard = card.contains { $0.state == .waiting }
    let currentStep = plan.steps.firstIndex { $0.status == .inProgress }
    let working = isLastRunning || !input.isLive ? 0 : context.agents.values.count { task in
      task.kind == .agent && task.parentId == nil && task.status.isActive && !(shownInCard && currentStep != nil && plan.agentSteps[task.id] == currentStep)
    }
    let isQueuedBehind = isLastRunning && turns.last?.prompt != nil
    let tail = Tail(prefixCount: elements.count, running: running, context: context, placed: placed, showsActivity: showsActivity, isQueuedBehind: isQueuedBehind, working: working)
    self.tail = tail

    if !elements.isEmpty { elements[0].spacing = 0 }

    return elements + tailElements(for: input, tail: tail)
  }

  /// A stream update can only change the running turn and the elements after it.
  public func streamingElements(for input: TranscriptInput) -> (start: Int, elements: [TranscriptElement])? {
    tail.map { ($0.prefixCount, tailElements(for: input, tail: $0)) }
  }

  private func tailElements(for input: TranscriptInput, tail: Tail) -> [TranscriptElement] {
    var context = tail.context
    var elements: [TranscriptElement] = []
    var placed = tail.placed
    var showsActivity = tail.showsActivity

    if let (turn, key) = tail.running {
      let built = build(turn, key: key, streaming: input.streaming, context: context)
      elements += built.elements
      placed.formUnion(built.placed)
      showsActivity = showsActivity || built.showsActivity
    }

    // Stream events can outrun the frame that opens their turn.
    if tail.running == nil, input.isLive, !input.streaming.isEmpty {
      context.isRunning = true
      context.activity = nil
      context.runs = []
      elements += blocks(entries(turnId: "tail", items: [], streaming: input.streaming, limits: [], context: context), tasks: [], context: context).elements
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
      // Pasted text shows after the typed text, as the CLI's echo joins the blocks.
      let pasted = prompt.attachments.compactMap(\.pastedText)
      let text = ([prompt.text] + pasted).filter { !$0.isEmpty }.joined(separator: "\n")
      let source = ([PromptAttachment.text(prompt.text, paths: PromptAttachment.paths(of: prompt.attachments, base: input.folder))] + pasted).filter { !$0.isEmpty }.joined(separator: "\n")
      elements.append(TranscriptElement(id: "sent/\(prompt.uuid)", kind: .prompt(text, images: images, files: files, source: source, isExpanded: unfolded.contains("sent/\(prompt.uuid)")), spacing: 22))
    }

    if tail.isQueuedBehind, !input.sent.isEmpty { elements.append(TranscriptElement(id: "sendNow", kind: .sendNow, spacing: 6)) }

    if let activity, !tail.isQueuedBehind { elements.append(activity) }

    if tail.working > 0 { elements.append(TranscriptElement(id: "working", kind: .status(subagentsWorking(tail.working)), spacing: 30)) }

    // A subagent's request has no row on the main thread, so its card goes last.
    for request in input.pending where !placed.contains(request.requestId) {
      elements.append(TranscriptElement(id: "permission/\(request.requestId)", kind: .permission(requestId: request.requestId)))
    }

    if tail.prefixCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

    return elements
  }

  private struct Plan {
    var steps: [(title: String, status: TaskItem.Status, session: String?)] = []
    /// The step that was in progress when each Agent call was made, by the call's id.
    var agentSteps: [String: Int] = [:]
    /// Whether each session this one started is still working, by its short name.
    var sessions: [String: Bool] = [:]
  }

  /// The desktop app's task list as the session's `update_plan` calls left it, and the state of the sessions its steps were handed to.
  private func plan(_ transcript: Transcript) -> Plan {
    var plan = Plan()
    var names: [String: String] = [:]

    // The app's notes say when a session it started ends a turn, and list each one's state.
    func read(_ note: String) {
      for finished in EnglishMarkers.finishedSessions(note) {
        if let name = names[finished.id] { plan.sessions[name] = false }
      }

      for linked in EnglishMarkers.linkedSessions(note) {
        names[linked.id] = linked.name
        plan.sessions[linked.name] = ["working", "needs the user"].contains(linked.state)
      }
    }

    for turn in transcript.turns {
      if let prompt = turn.prompt?.text { read(prompt) }

      for item in turn.items {
        if case .prompt(let blocks, _, _) = item.content { read(blocks.text) }

        guard case .toolCall(let id) = item.content, let call = transcript.toolCall(id) else { continue }

        if call.name == "mcp__ccd_session__start_session", let name = call.input["name"]?.string, let started = call.result.flatMap({ EnglishMarkers.startedSessionId($0.text) }) {
          names[started] = name
          plan.sessions[name] = true
        }

        if call.name == "SendMessage", let name = call.input["to"]?.string.flatMap({ names[$0] }) { plan.sessions[name] = true }

        if call.name == "Agent" || call.name == "Task" { plan.agentSteps[id] = plan.steps.firstIndex { $0.status == .inProgress } }

        guard call.name == planToolName, !call.isError else { continue }

        let input = call.input

        // A new list starts over, so agents started under the old one belong to none of its steps.
        if let items = input["items"]?.array {
          plan.steps = items.map { (title: $0["content"]?.string ?? "", status: $0["status"]?.string.flatMap(TaskItem.Status.init) ?? .pending, session: $0["session"]?.string) }
          plan.agentSteps = [:]
        }

        if input["advance"]?.bool == true {
          if let current = plan.steps.firstIndex(where: { $0.status == .inProgress }) { plan.steps[current].status = .completed }

          if let next = plan.steps.firstIndex(where: { $0.status == .pending }) { plan.steps[next].status = .inProgress }
        }

        for number in (input["done"]?.array ?? []).compactMap(\.int) where plan.steps.indices.contains(number - 1) { plan.steps[number - 1].status = .completed }

        if let number = input["start"]?.int, plan.steps.indices.contains(number - 1) { plan.steps[number - 1].status = .inProgress }
      }
    }

    return plan
  }

  /// The card the last turn ends with: the plan while the turn runs and a step is left, or, once a turn that changed the plan ends,
  /// the plan while agents its current step started still run. Without a plan, the CLI's task list while the turn runs.
  private func cardSteps(_ plan: Plan, tasks: [TaskItem], isRunning: Bool, hasPlanned: Bool, agents: [String: ClaudeTask]) -> [PlanStep] {
    let state: (TaskItem.Status) -> PlanStep.State = { $0 == .completed ? .done : $0 == .inProgress ? .running : .pending }

    guard !plan.steps.isEmpty else { return isRunning ? tasks.map { PlanStep(title: $0.status == .inProgress ? $0.activeForm ?? $0.subject : $0.subject, state: state($0.status)) } : [] }

    var steps = plan.steps.map { step in PlanStep(title: step.title, state: state(step.status), session: step.session.map { ($0, plan.sessions[$0] ?? false) }) }
    let handedOff = steps.contains { $0.session?.isWorking == true }

    if isRunning { return steps.contains { $0.state != .done } || handedOff ? steps : [] }

    guard hasPlanned else { return [] }

    // Steps handed to sessions that still work wait on them, as a step waits on its agents.
    for index in steps.indices where steps[index].session?.isWorking == true && steps[index].state != .done { steps[index].state = .waiting }

    guard let current = plan.steps.firstIndex(where: { $0.status == .inProgress }) else { return handedOff ? steps : [] }

    let working = plan.agentSteps.count { $0.value == current && agents[$0.key]?.status.isActive == true }
    guard working > 0 || handedOff else { return [] }

    if working > 0 {
      steps[current].state = .waiting
      steps[current].note = subagentsWorking(working)
    }

    return steps
  }

  private func subagentsWorking(_ count: Int) -> String { count == 1 ? "1 subagent working" : "\(count) subagents working" }

  private func agentState(_ task: ClaudeTask?, isLive: Bool) -> AgentState? {
    task.map { AgentState(status: $0.status, isLive: isLive, usage: $0.usage, summary: $0.summary) }
  }

  /// Whether what a kept turn showed of its agents and unanswered calls still holds. Neither changes the turn's own frames.
  private func isCurrent(_ cached: CachedTurn, context: Context) -> Bool {
    cached.built.agentIds.map { agentState(context.agents[$0], isLive: context.isLive) } == cached.agents && cached.built.openCallIds.allSatisfy { context.transcript.toolCall($0)?.result == nil }
  }

  private func build(_ turn: Turn, key: TurnKey, streaming: [StreamingMessage.Block], context: Context) -> BuiltTurn {
    var built = BuiltTurn()
    // A subagent's message that opens the turn folds with the turn's first calls.
    var leading: [Entry] = []
    // The turn's prompt is its first echoed message, and its attached files' paths are kept under that message's uuid.
    let paths = context.transcript.messages[turn.messageRange].first { $0.raw["isReplay"]?.bool == true }?.uuid.flatMap { context.attachedPaths[$0] } ?? []

    if let run = ShellRun(prompt: turn.prompt?.text) {
      if !key.isAttached { built.elements.append(TranscriptElement(id: "\(turn.id)/shell", kind: .shell(command: run.command, output: run.output), spacing: 22)) }
    } else if let prompt = turn.prompt?.text, !messages(id: "", text: prompt, handback: turn.handback, context: context).isEmpty {
      leading = [.prompt(id: "\(turn.id)/prompt", text: prompt, images: [], origin: turn.origin, handback: turn.handback)]
    } else if let prompt = turn.prompt, let kind = promptKind(prompt.text, images: thumbnails(prompt, id: "\(turn.id)/prompt"), paths: paths, origin: turn.origin, id: "\(turn.id)/prompt", folder: context.folder) {
      built.elements.append(TranscriptElement(id: "\(turn.id)/prompt", kind: kind, spacing: 22))
    }

    // The CLI writes its message that a usage limit was hit as an assistant reply.
    let limits = Set(context.transcript.messages[turn.messageRange].filter { $0.raw["error"]?.string == "rate_limit" }.compactMap(\.uuid))
    var body = blocks(leading + entries(turnId: String(turn.id), items: turn.items, streaming: streaming, limits: limits, context: context), tasks: key.tasks, context: context)

    // The desktop app leaves more room under a prompt than between a turn's own blocks.
    if !built.elements.isEmpty, !body.elements.isEmpty { body.elements[0].spacing = 34 }

    built.elements += body.elements
    built.placed = body.placed
    built.agentIds = body.agentIds
    built.openCallIds = body.openCallIds
    built.showsActivity = body.showsActivity

    let wrapUp = turn.items.reversed().lazy.compactMap { item -> ToolCall? in
      guard case .toolCall(let callId) = item.content else { return nil }
      return context.transcript.toolCall(callId).flatMap { wrapUpToolNames.contains($0.name) ? $0 : nil }
    }.first

    let step = wrapUp.map { NextStep(input: $0.input) }
    // No box for a recap that leaves the user nothing to answer, as in the desktop app; the closing message says the rest.
    let hasCard = step?.ask != nil || step?.actions.isEmpty == false

    if let wrapUp, context.isLatest, hasCard, !dismissed.contains("\(turn.id)/next") {
      built.elements.append(TranscriptElement(id: "\(turn.id)/next", kind: .nextStep(NextStep(input: wrapUp.input))))
    } else if let wrapUp, !key.isFollowedByRun, let ask = NextStep(input: wrapUp.input).ask {
      let id = "\(turn.id)/ask"
      let isExpanded = toggled.contains(id)
      let recap = NextStep(input: wrapUp.input).recap
      built.elements.append(TranscriptElement(id: id, kind: .ask(ask, isExpanded: isExpanded), spacing: 30))

      if isExpanded, !recap.isEmpty { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail([.report(recap)]), spacing: 8)) }
    }

    if turn.status != .running, !key.continuesInNext, let footer = footer(for: turn, in: context.transcript) {
      let replies = turn.items.compactMap { item -> String? in
        guard case .text(let text) = item.content, !text.allSatisfy(\.isWhitespace) else { return nil }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
      }

      built.elements.append(TranscriptElement(id: "\(turn.id)/footer", kind: .footer(TurnFooter(text: footer, replies: replies.joined(separator: "\n\n")))))
    }

    if let mode = key.switchedMode { built.elements.insert(TranscriptElement(id: "\(turn.id)/mode", kind: .notice(symbol: "hand.raised", text: String(localized: .transcriptModeSwitched(mode: modeName(mode))), source: "")), at: 0) }

    for index in built.elements.indices { built.elements[index].turn = turn.id }

    return built
  }

  /// The rows a prompt the app or a subagent sent reads as, each folding with the calls around it. An empty `name` leaves a row out of a group's summary.
  /// A note that a session this one started finished a turn reads "Message from nested session" and its title, and opens to its report;
  /// the desktop app's request to report back on those sessions reads "The app asked Claude to report back".
  /// A subagent's hand-back reads "Message from subagent" and the agent's description, and opens to the report.
  /// Its notice that it ended reads "Background subagent completed · Seed transcripts · took 4m 1s", with the branch of a worktree it worked in
  /// after that and its path as the tooltip, or says it failed or was stopped. It opens to the report the notice carries when no hand-back brought it; otherwise a click shows
  /// the subagent's conversation.
  private func messages(id: String, text: String, handback: Handback?, context: Context) -> [(row: ToolRow, detail: [DetailBlock], name: String)] {
    if let handback {
      let task = context.agents.values.first { $0.taskId == handback.agentId }
      let row = ToolRow(id: id, verb: "Message from subagent", target: task?.description ?? "", isExpanded: isOpen(id))
      return [(row, [.report(handback.report)], "SubagentMessage")]
    }

    var rows: [(row: ToolRow, detail: [DetailBlock], name: String)] = []
    let rowId = { rows.isEmpty ? id : "\(id)#\(rows.count)" }

    // One prompt can carry several notices, each in tags of its own.
    for notice in text.matches(of: /<task-notification>([\s\S]*?)<\/task-notification>/) {
      let body = notice.1
      guard let fields = body.firstMatch(of: /<task-id>([^<]+)<\/task-id>[\s\S]*?<status>([^<]+)<\/status>[\s\S]*?<summary>([^<]*)<\/summary>/),
            let ending = agentEndings[String(fields.2)],
            !EnglishMarkers.isWaitingOnBackgroundWork(String(fields.3)),
            let task = context.agents.values.first(where: { $0.kind == .agent && $0.taskId == String(fields.1) }) else { continue }

      let took = body.firstMatch(of: /<duration_ms>(\d+)<\/duration_ms>/).flatMap { Int($0.1) }.map { "took " + durationText(.milliseconds($0)) }
      let branch = body.firstMatch(of: /<worktreeBranch>([^<]+)<\/worktreeBranch>/).map { "on " + $0.1 }
      let report = body.firstMatch(of: /<result>([\s\S]*?)<\/result>/).map { String($0.1).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
      var row = ToolRow(id: rowId(), verb: [ending.verb, task.description, took, branch].compactMap { $0 }.joined(separator: " \u{B7} "), target: "", isExpanded: isOpen(rowId()))
      row.tooltip = body.firstMatch(of: /<worktreePath>([^<]+)<\/worktreePath>/).map { String($0.1) } ?? ""

      guard report.isEmpty || context.handedBack.contains(String(fields.1)) else {
        rows.append((row, [.report(report)], ending.name))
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

  /// Nil for a task notification, which the desktop app does not show, and for a prompt that holds only notes for Claude. A slash
  /// command reads as typed, and what a local one printed as a notice. A prompt sent with attached files has their `paths` on its
  /// first line, and shows the files and the text after that line.
  private func promptKind(_ prompt: String, images: [Thumbnail], paths: [String], origin: String?, id: String, folder: URL?) -> TranscriptElement.Kind? {
    guard origin != "task_notification" else { return nil }

    var prompt = prompt.unwrappedPrompt

    if let output = commandOutput(prompt) {
      guard !output.isEmpty else { return nil }

      return .notice(symbol: "terminal", text: oneLine(output, limit: 120), source: output)
    }

    if let name = prompt.firstMatch(of: /<command-name>([^<]*)<\/command-name>/) {
      let arguments = prompt.firstMatch(of: /<command-args>([\s\S]*?)<\/command-args>/).map { String($0.1) } ?? ""
      prompt = [String(name.1), arguments].filter { !$0.isEmpty }.joined(separator: " ")
    }

    guard !prompt.allSatisfy(\.isWhitespace) || !images.isEmpty else { return nil }

    let symbols = ["scheduled": "clock", "peer": "arrow.left.arrow.right", "auto_continuation": "arrow.clockwise"]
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
  private func commandOutput(_ text: String) -> String? {
    guard let output = text.firstMatch(of: /<local-command-(stdout|stderr)>([\s\S]*?)<\/local-command-\1>/) else { return nil }

    return String(output.2).replacing(/\u{1B}\[[0-9;]*[A-Za-z]/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// How a line the CLI wrote for the user reads: "Connection lost while your computer was asleep · retry 2 of 10", a note such as an idle
  /// compaction, a local command's output, "Pull request owner/repo#12", which links to it, the CLI's own words on a switch to another
  /// model, one of its notifications, or that a full disk kept the transcript from being saved. Nil for a line with nothing to show.
  private func notice(_ type: String, _ line: JSONValue) -> (symbol: String, text: String, source: String, link: URL?)? {
    switch type {
    case "api_error":
      guard let error = line["error"]?["formatted"]?.string ?? line["error"]?["message"]?.string else { return nil }

      let retry = line["retryAttempt"]?.int.flatMap { attempt in line["maxRetries"]?.int.map { "retry \(attempt) of \($0)" } }
      return ("exclamationmark.triangle", [error, retry].compactMap { $0 }.joined(separator: " \u{B7} "), "", nil)
    case "informational":
      guard let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }

      return ("info.circle", oneLine(text, limit: 120), text, nil)
    case "local_command":
      guard let output = commandOutput(line["content"]?.string ?? ""), !output.isEmpty else { return nil }

      return ("terminal", oneLine(output, limit: 120), output, nil)
    case "pr-link":
      guard let number = line["prNumber"]?.int, let repository = line["prRepository"]?.string, let link = line["prUrl"]?.string.flatMap(URL.init(string:)) else { return nil }

      return ("arrow.triangle.pull", "Pull request \(repository)#\(number)", link.absoluteString, link)
    case "model_fallback", "model_consent_fallback", "model_refusal_fallback":
      guard let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }

      return ("exclamationmark.triangle", oneLine(text, limit: 120), text, nil)
    case "model_refusal_no_fallback":
      let text = line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard text.isEmpty else { return ("exclamationmark.triangle", oneLine(text, limit: 120), text, nil) }

      return ("exclamationmark.triangle", String(localized: .transcriptModelDeclined), "", nil)
    case "notification":
      guard let text = line["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }

      return (["error", "warning"].contains(line["color"]?.string) ? "exclamationmark.triangle" : "bell", oneLine(text, limit: 120), text, nil)
    case "session_writes_lost":
      guard line["lost"]?.array?.contains(.string("transcript")) == true else { return nil }

      return ("externaldrive.badge.exclamationmark", String(localized: .transcriptWritesLost), "", nil)
    default:
      return nil
    }
  }

  /// A turn's items, then the blocks still streaming. An item's id is its place in the turn,
  /// so a streamed block keeps its id, and its text in the view, when its frame arrives.
  /// Text from a message in `limits` shows as a notice.
  private func entries(turnId: String, items: [TurnItem], streaming: [StreamingMessage.Block], limits: Set<String>, context: Context) -> [Entry] {
    var entries: [Entry] = []
    var retryId: String?

    for (index, item) in items.enumerated() {
      let id = "\(turnId)/\(index)"

      switch item.content {
      case .text(let text):
        guard !text.allSatisfy(\.isWhitespace) else { break }

        entries.append(limits.contains(String(item.id.prefix { $0 != "#" })) ? .limit(id: id, text: text) : .reply(id: id, text: text))
      case .thinking(let text):
        if !text.allSatisfy(\.isWhitespace) { entries.append(.thought(id: id, text: text)) }
      case .toolCall(let callId):
        guard let call = context.transcript.toolCall(callId), !unshownToolNames.contains(call.name) else { break }

        if call.name == "AskUserQuestion", call.status == .completed {
          entries.append(.question(id: callId, call: call))
        } else if call.name == "AskUserQuestion", let words = call.result?.text, words.hasPrefix(ownWordsPrefix) {
          // A reply typed in the prompt reads as the user's message under the question it answered.
          entries.append(.question(id: callId, call: call))
          entries.append(.prompt(id: "\(callId)/reply", text: String(words.dropFirst(ownWordsPrefix.count)), images: [], origin: nil, handback: nil))
        } else if call.name == "SendUserFile", call.status == .completed {
          entries.append(.sentFile(id: callId, call: call))
        } else if call.name == "ReportFindings", call.status == .completed {
          entries.append(.review(id: callId, call: call))
        } else if call.name == widgetToolName, call.status == .completed, call.input["widget_code"]?.string != nil {
          entries.append(.widget(id: callId, call: call))
        } else {
          entries.append(.tool(id: callId, name: call.name, input: call.input, call: call))
        }
      case .prompt(let blocks, let origin, let handback):
        // Of the task notices only a subagent's finishing shows; the others would split the calls around them.
        let images = thumbnails(blocks, id: id)
        guard !blocks.text.allSatisfy(\.isWhitespace) || !images.isEmpty, origin != "task_notification" || !messages(id: id, text: blocks.text, handback: handback, context: context).isEmpty else { break }

        entries.append(.prompt(id: id, text: blocks.text, images: images, paths: context.attachedPaths[String(item.id.prefix { $0 != "#" })] ?? [], origin: origin, handback: handback))
      case .compaction(let trigger):
        entries.append(.compaction(id: id, trigger: trigger))
      case .notice(let type, let line):
        guard let notice = notice(type, line) else { break }

        // A request retried several times reads as its last retry.
        if type == "api_error", case .notice(let lastId, _, _, _, _)? = entries.last, lastId == retryId { entries.removeLast() }

        if type == "api_error" { retryId = id }

        entries.append(.notice(id: id, symbol: notice.symbol, text: notice.text, source: notice.source, link: notice.link))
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
        guard !unshownToolNames.contains(name) else { break }

        // The input JSON rarely parses before the block ends, and the row needs none of it to say what is running.
        entries.append(.tool(id: callId, name: name, input: (try? JSONValue(parsing: Data(partialInput.utf8))) ?? [:], call: nil))
      case .other:
        break
      }
    }

    return entries
  }

  /// Folds runs of finished tool calls into groups and lays the entries out as elements, with the task list card after them.
  private func blocks(_ entries: [Entry], tasks: [PlanStep], context: Context) -> BuiltTurn {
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

      let run = Array(entries[index..<end])
      // Subagent messages fold only with calls; on their own each shows as its row.
      let hasCall = run.contains { if case .tool = $0 { true } else { false } }
      // While the turn runs, its last calls fold under what it is doing, as the desktop app shows them.
      let live = context.isRunning && end == entries.count && hasCall ? context.activity : nil

      for case .tool(let id, previewToolName, _, let call?) in run {
        guard let page = PageCard(id: id, call: call) else { continue }

        built.elements.append(TranscriptElement(id: "\(id)/page", kind: .page(page), spacing: 10))
      }

      if hasCall, run.count > 1 || live != nil {
        if live != nil { liveStart = built.elements.count }

        group(run, live: live, into: &built, context: context)
        built.showsActivity = live != nil
      } else {
        for entry in run { single(entry, into: &built, context: context) }
      }

      // A prompt taken mid-turn gets the room a turn's own prompt does.
      if followsPrompt, start < built.elements.count { built.elements[start].spacing = 34 }

      if case .prompt = run[0], start < built.elements.count, case .prompt = built.elements[start].kind { followsPrompt = true } else { followsPrompt = false }

      index = end
    }

    // The task list follows what the turn has shown so far, above what it is doing now.
    if !tasks.isEmpty { built.elements.insert(TranscriptElement(id: "tasks", kind: .tasks(tasks)), at: liveStart ?? built.elements.count) }

    return built
  }

  /// A tool call folds into a group unless it waits on a permission card, which shows under its own row. So does a subagent's message.
  private func folds(_ entry: Entry, context: Context) -> Bool {
    if case .prompt(let id, let text, _, _, _, let handback) = entry { return !messages(id: id, text: text, handback: handback, context: context).isEmpty }

    guard case .tool(let id, _, _, _) = entry else { return false }

    return !context.pending.contains { $0.toolUseId == id }
  }

  /// Each `<details>` block as a link that opens or closes it: a disclosure triangle and its summary, then its body while open.
  private func details(_ text: String, id: String) -> String {
    guard text.contains("<details>") else { return text }

    var number = 0
    return text.replacing(/(?s)<details>\s*(?:<summary>(.*?)<\/summary>)?(.*?)<\/details>/) { match in
      let detailsId = "\(id)/details\(number)"
      let isOpen = toggled.contains(detailsId)
      let summary = match.1.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "\u{2026}"
      let link = "[\(isOpen ? "\u{25BE}" : "\u{25B8}") \(summary)](\(toggleScheme):\(detailsId))"
      number += 1
      return isOpen ? "\(link)\n\n\(match.2.trimmingCharacters(in: .whitespacesAndNewlines))" : link
    }
  }

  private func single(_ entry: Entry, into built: inout BuiltTurn, context: Context) {
    switch entry {
    case .reply(let id, let text):
      var rest = text[...]
      var pieces = 0

      // A reply splits after each code block a command was run from, with the command's output between the halves.
      for block in fencedBlocks(text) {
        let blockRuns = context.runs.filter { $0.command == block.code }
        guard !blockRuns.isEmpty else { continue }

        let piece = text[rest.startIndex..<block.end].trimmingCharacters(in: .whitespacesAndNewlines)

        if !piece.isEmpty { built.elements.append(TranscriptElement(id: pieces == 0 ? id : "\(id)/\(pieces)", kind: .reply(piece))) }

        // Each run of the command shows its own output, in the order they ran.
        for (number, run) in blockRuns.enumerated() {
          built.elements.append(TranscriptElement(id: number == 0 ? "\(id)/run\(pieces)" : "\(id)/run\(pieces)-\(number)", kind: .shell(command: nil, output: run.output), spacing: 6))
        }

        rest = text[block.end...]
        pieces += 1
      }

      let piece = rest.trimmingCharacters(in: .whitespacesAndNewlines)
      let pieceId = pieces == 0 ? id : "\(id)/\(pieces)"

      if !piece.isEmpty { built.elements.append(TranscriptElement(id: pieceId, kind: .reply(details(piece, id: pieceId)), source: piece)) }
    case .thought(let id, let text):
      built.elements.append(TranscriptElement(id: id, kind: .thought(text.trimmingCharacters(in: .whitespacesAndNewlines))))
    case .prompt(let id, let text, let images, let paths, let origin, let handback):
      let messages = messages(id: id, text: text, handback: handback, context: context)

      for message in messages {
        built.elements.append(TranscriptElement(id: message.row.id, kind: .tool(message.row)))

        if message.row.isExpanded { built.elements.append(TranscriptElement(id: "\(message.row.id)/detail", kind: .detail(message.detail), spacing: 8)) }
      }

      guard messages.isEmpty else { return }

      guard let kind = promptKind(text, images: images, paths: paths, origin: origin, id: id, folder: context.folder) else { break }

      var isBubble = false

      if case .prompt = kind { isBubble = true }

      built.elements.append(TranscriptElement(id: id, kind: kind, spacing: isBubble ? 22 : 18))
    case .compaction(let id, let trigger):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: "arrow.down.right.and.arrow.up.left", text: trigger == "auto" ? "Conversation compacted automatically" : "Conversation compacted", source: "")))
    case .limit(let id, let text):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: "hourglass", text: text.trimmingCharacters(in: .whitespacesAndNewlines), source: "")))
    case .notice(let id, let symbol, let text, let source, let link):
      built.elements.append(TranscriptElement(id: id, kind: .notice(symbol: symbol, text: text, source: source, link: link)))
    case .question(let id, let call):
      question(id: id, call: call, into: &built, context: context)
    case .review(let id, let call):
      review(id: id, call: call, into: &built, context: context)
    case .widget(let id, let call):
      let title = (call.input["title"]?.string ?? "").replacingOccurrences(of: "_", with: " ")
      built.elements.append(TranscriptElement(id: "\(id)/widget", kind: .widget(Widget(id: id, title: title, code: call.input["widget_code"]?.string ?? ""))))
    case .sentFile(let id, let call):
      if let caption = call.input["caption"]?.string, !caption.allSatisfy(\.isWhitespace) { built.elements.append(TranscriptElement(id: "\(id)/caption", kind: .reply(caption))) }

      for (index, file) in SentFileShowing.files(of: call, in: context.folder).enumerated() {
        let sent = SentFile(id: "\(id)/\(index)", path: file.url.path)

        switch file.showing {
        case .inline:
          built.elements.append(TranscriptElement(id: sent.id, kind: .image(sent), spacing: 8))
        case .card:
          built.elements.append(TranscriptElement(id: sent.id, kind: .file(sent), spacing: 8))
        case .viewer:
          var row = row(id: sent.id, name: "SendUserFile", input: call.input, call: call, context: context)
          row.verb = "Sent"
          row.target = file.url.lastPathComponent
          row.copy = CopySource(title: "Copy Path", text: sent.path)
          row.file = sent.path
          row.opens = false
          row.isExpanded = false
          row.tooltip = sent.path
          built.elements.append(TranscriptElement(id: row.id, kind: .tool(row)))
        }
      }
    case .tool(let id, let name, let input, let call):
      var row = row(id: id, name: name, input: input, call: call, context: context)

      // A finished command on its own with no description reads as a summary; its text is in the tooltip and the detail.
      if name == "Bash", row.verb == toolPhrase(for: name).past, !row.target.isEmpty {
        row.verb = "Ran a command"
        row.target = ""
      }

      built.elements.append(TranscriptElement(id: id, kind: .tool(row)))

      if context.agents[id] != nil { built.agentIds.append(id) }

      if call?.result == nil { built.openCallIds.append(id) }

      for request in context.pending where request.toolUseId == id {
        built.elements.append(TranscriptElement(id: "permission/\(request.requestId)", kind: .permission(requestId: request.requestId), spacing: 8))
        built.placed.insert(request.requestId)
      }

      let detail = detail(id: id, name: name, input: input, call: call, context: context)

      if row.isExpanded, !detail.isEmpty { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail(detail), spacing: 8)) }
    }
  }

  /// A run of calls as one summary sentence, "Ran 4 commands, edited a file, 1 failed", or as the `live` activity while the turn runs.
  private func group(_ run: [Entry], live: Activity?, into built: inout BuiltTurn, context: Context) {
    var rows: [(row: ToolRow, detail: [DetailBlock])] = []
    var calls: [(name: String, target: String)] = []

    for entry in run {
      if case .prompt(let id, let text, _, _, _, let handback) = entry {
        for message in messages(id: id, text: text, handback: handback, context: context) {
          rows.append((message.row, message.row.isExpanded ? message.detail : []))

          if !message.name.isEmpty { calls.append((message.name, "")) }
        }
      }

      guard case .tool(let id, let name, let input, let call) = entry else { continue }

      let row = row(id: id, name: name, input: input, call: call, context: context)
      rows.append((row, row.isExpanded ? detail(id: id, name: name, input: input, call: call, context: context) : []))
      // A Write that replaced a file counts as an edit. A call that did not do its work counts apart, at the summary's end.
      if ![.notDone, .stopped].contains(row.state) { calls += (isUpdate(name, call: call) ? ["Edit"] : phraseNames(name, input: input)).map { ($0, toolPath(name, input: input) ?? row.target) } }

      if context.agents[id] != nil { built.agentIds.append(id) }

      if call?.result == nil { built.openCallIds.append(id) }
    }

    let id = "group/\(rows[0].row.id)"
    let isExpanded = isOpen(id, hasRows: true)
    let denied = rows.count { $0.row.note.hasPrefix("Denied") }
    let failed = rows.count { [.failed, .notDone].contains($0.row.state) } - denied
    let stopped = rows.count { $0.row.state == .stopped }
    let text = [toolSummary(calls), denied > 0 ? "\(denied) denied" : "", failed > 0 ? "\(failed) failed" : "", stopped > 0 ? "\(stopped) stopped" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    let summary = text.prefix(1).uppercased() + text.dropFirst()

    let reads = Set(calls.filter { $0.name == "Read" }.map { ($0.target as NSString).lastPathComponent })
    let file = reads.count == 1 && summary.hasSuffix("read \(reads.first!)") ? reads.first! : ""
    let header = GroupRow(id: id, summary: summary, file: file, added: rows.reduce(0) { $0 + $1.row.added }, removed: rows.reduce(0) { $0 + $1.row.removed }, isExpanded: isExpanded, activity: live, thumbnails: Array(rows.flatMap(\.row.thumbnails).prefix(4)))
    built.elements.append(TranscriptElement(id: id, kind: .group(header)))
    guard isExpanded else { return }

    for (index, entry) in rows.enumerated() {
      let isLast = index == rows.count - 1
      built.elements.append(TranscriptElement(id: entry.row.id, kind: .tool(entry.row), spacing: index == 0 ? 8 : 0, box: BoxSlot(isFirst: index == 0, isLast: isLast && entry.detail.isEmpty)))

      if !entry.detail.isEmpty {
        built.elements.append(TranscriptElement(id: "\(entry.row.id)/detail", kind: .detail(entry.detail), spacing: 0, box: BoxSlot(isLast: isLast)))
      }
    }
  }

  /// The questions with the answers picked, or one row when the user answered in the chat instead.
  private func question(id: String, call: ToolCall, into built: inout BuiltTurn, context: Context) {
    let answers = call.output?["answers"]?.object ?? [:]
    let questions = (call.input["questions"]?.array ?? []).map { item in
      let text = item["question"]?.string ?? ""
      return (text: text, header: item["header"]?.string ?? text, answer: answers[text]?.string ?? answers[text]?.array?.compactMap(\.string).joined(separator: ", "))
    }

    // The CLI fills in this answer for a question the user skipped by sending a message; Theseus refuses the form for a reply typed in the prompt.
    if questions.contains(where: { $0.answer.map(EnglishMarkers.isUnanswered) == true }) || call.result?.text.hasPrefix(ownWordsPrefix) == true {
      var row = row(id: id, name: call.name, input: call.input, call: call, context: context)
      row.verb = "Asked " + questions.map { "\u{201C}\($0.header)\u{201D}" }.joined(separator: ", ")
      row.target = ""
      row.state = .completed
      row.note = "Replied in chat"
      built.elements.append(TranscriptElement(id: id, kind: .tool(row)))

      if row.isExpanded { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail([.report(questions.map(\.text).joined(separator: "\n\n"))]), spacing: 8)) }

      return
    }

    built.elements.append(TranscriptElement(id: id, kind: .question(questions.map { AnsweredQuestion(question: $0.text, answer: $0.answer) }), box: BoxSlot(isFirst: true, isLast: true)))
  }

  /// A review's findings in a card. A report of what was done about them is one row, "Code review 1 fixed, 5 skipped", that opens to its card.
  private func review(id: String, call: ToolCall, into built: inout BuiltTurn, context: Context) {
    let items = call.input["findings"]?.array ?? []
    let level = call.input["level"]?.string.map { ($0 == "xhigh" ? "Extra high" : $0.capitalized) + " effort" }
    let total = items.count == 1 ? "1 finding" : "\(items.count) findings"
    let findings = items.enumerated().map { index, item in
      let findingId = "\(id)/\(index)"
      let title = item["short_summary"]?.string ?? oneLine(item["summary"]?.string ?? "", limit: 80)
      let detail = [item["summary"]?.string, item["failure_scenario"]?.string].compactMap { $0 }.joined(separator: "\n\n")
      return ReviewFinding(id: findingId, file: ((item["file"]?.string ?? "") as NSString).lastPathComponent, title: title, detail: detail, severity: item["severity"]?.string, outcome: item["outcome"]?.string ?? context.outcomes[findingKey(item)], isExpanded: isOpen(findingId))
    }
    let card = TranscriptElement(id: id, kind: .review(ReviewCard(heading: [level, total].compactMap { $0 }.joined(separator: ", "), findings: findings)), box: BoxSlot(isFirst: true, isLast: true))

    guard items.contains(where: { $0["outcome"] != nil }) else { return built.elements.append(card) }

    let counts = [("fixed", "fixed"), ("skipped", "skipped"), ("no_change_needed", "needed no change")].compactMap { outcome, words in
      let count = findings.count { $0.outcome == outcome }
      return count > 0 ? "\(count) \(words)" : nil
    }
    let rowId = "\(id)/outcome"
    let isExpanded = isOpen(rowId, hasRows: true)
    built.elements.append(TranscriptElement(id: rowId, kind: .group(GroupRow(id: rowId, summary: ["Code review", counts.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " "), isExpanded: isExpanded))))

    if isExpanded {
      var open = card
      open.spacing = 8
      built.elements.append(open)
    }
  }

  private func row(id: String, name: String, input: JSONValue, call: ToolCall?, context: Context) -> ToolRow {
    let names = phraseNames(name, input: input)
    let phrase = toolPhrase(for: names.count == 1 ? names[0] : name)
    var target = toolTarget(name, input: input)
    let duration = call?.duration.map(durationText)

    // A session this one started reads as its title.
    if name.hasPrefix("mcp__ccd_session_mgmt__") || name.hasSuffix("archive_session") && name.hasPrefix("mcp__theseus__"), let sessionId = input["session_id"]?.string {
      let started = context.transcript.toolCalls.first { $0.name == "mcp__ccd_session__start_session" && $0.result?.text.contains(sessionId) == true }
      target = started?.input["title"]?.string ?? ""
    }

    var row = ToolRow(id: id, verb: phrase.present, target: target, isExpanded: isOpen(id))
    var notes: [String] = []
    var tips: [String] = []

    switch call?.status {
    case .completed:
      row.state = .completed
      row.verb = phrase.past
    case .failed:
      // The CLI wraps a call it refused before running in tool_use_error.
      // A print-mode CLI records no kind for a call its user interrupted, only the interruption line as its result.
      let halt = call?.halt ?? (EnglishMarkers.isInterruption(call?.result?.text ?? "") ? .stopped : nil)

      // Only a command runs before it fails; any other tool that reports an error did not do what its verb says.
      // So does a subagent, which reads in the present because it did not finish.
      let isAgent = context.agents[id] != nil
      let ran = halt == nil && (name == "Bash" || name == terminalRun || isAgent) && call?.result?.text.hasPrefix("<tool_use_error>") != true
      row.state = halt == .stopped ? .stopped : ran ? .failed : .notDone

      switch row.state {
      case .notDone: row.verb = phrase.failed
      case .failed where !isAgent: row.verb = phrase.past
      default: row.verb = phrase.present
      }

      if halt == .denied { notes.append("Denied") }
    default:
      // A question waits on an answer, not an approval, so its row reads as running.
      let isPending = name != "AskUserQuestion" && context.pending.contains { $0.toolUseId == id }
      row.state = isPending ? .waiting : context.isRunning ? .running : .stopped
    }

    if row.state == .completed, isUpdate(name, call: call) { row.verb = "Updated" }

    // A background agent's call returns as soon as the agent starts, so its task says whether it runs, finished, failed or was stopped.
    if call?.status != .failed, row.state != .waiting, let task = context.agents[id] {
      if task.status.isActive {
        row.state = context.isRunning || task.isBackground && context.isLive ? .running : .stopped
      } else if task.status == .completed {
        row.state = .completed
      } else {
        row.state = task.status == .failed ? .failed : .stopped
      }

      row.verb = row.state == .completed ? phrase.past : phrase.present
    }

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

    if let command = input["command"]?.string, name == "Bash" || name == terminalRun {
      row.copy = CopySource(title: "Copy Command", text: command)
      tips.append(command)
    } else if let path = toolPath(name, input: input) {
      row.copy = CopySource(title: "Copy Path", text: path)
      tips.append(path)
    } else if name == ViewerItems.showFileToolName, let path = input["path"]?.string {
      row.copy = CopySource(title: "Copy Path", text: path)
      row.file = path
      row.opens = false
      row.isExpanded = false
      tips.append(path)
    } else if !target.isEmpty {
      tips.append(target)
    }

    // A polled task's state: "running", "completed".
    if name == "TaskOutput", let status = call?.result?.text.firstMatch(of: /<status>([^<]*)<\/status>/) { notes.append(status.1.replacingOccurrences(of: "_", with: " ")) }

    if let duration {
      tips.append(duration)

      if level == .everything { notes.append(duration) }
    }

    // A command reads as its description as written; the row's mark shows whether it runs or finished.
    if name == "Bash", let description = input["description"]?.string, !description.isEmpty, row.verb == phrase.past || row.verb == phrase.present {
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

  /// The images among a prompt's or a result's blocks.
  private func thumbnails(_ blocks: [ContentBlock], id: String) -> [Thumbnail] {
    blocks.enumerated().compactMap { index, block in
      guard case .image(.base64(let data, _)) = block else { return nil }

      return Thumbnail(id: "\(id)/\(index)", data: data)
    }
  }

  /// A Write whose file already existed, which the CLI reports as an update.
  private func isUpdate(_ name: String, call: ToolCall?) -> Bool {
    name == "Write" && call?.output?["type"]?.string == "update"
  }

  /// What an expanded row shows: Bash's command and output, an edit's patch, anything else's result text.
  private func detail(id: String, name: String, input: JSONValue, call: ToolCall?, context: Context) -> [DetailBlock] {
    var blocks: [DetailBlock] = []
    // The CLI's display leaves out the sandbox's report of denied access, which is for Claude.
    var result = call?.result.map { $0.text.replacing(/<sandbox_violations>[\s\S]*?<\/sandbox_violations>/, with: "").trimmingCharacters(in: .newlines).unwrappingOutput } ?? ""

    // A polled task's result tags its fields; only its output is for the user.
    if name == "TaskOutput", result.hasPrefix("<retrieval_status>") { result = result.firstMatch(of: /<output>\n?([\s\S]*?)\n?<\/output>/).map { String($0.1) } ?? "" }

    if name == "Bash" || name == terminalRun, let command = input["command"]?.string {
      let shown = bounded("$ " + command)
      blocks.append(.command(shown.text))
      blocks += shown.trailer
    } else if toolPhrase(for: name).past.hasPrefix("Used ") {
      // A tool without a phrase of its own says nothing about its input in the row, so the detail shows it.
      let json = readableJSON(input)

      if !json.isEmpty {
        let shown = bounded(json)
        blocks.append(.output(shown.text, language: "json"))
        blocks += shown.trailer
      }
    }

    guard let call, call.result != nil else { return blocks }

    // The words the CLI gives Claude for a call that was refused or stopped are for Claude; the row already says what happened.
    if call.halt != nil { return blocks + (EnglishMarkers.refusalComment(result).map { [.report($0)] } ?? []) }

    let patch = call.isError ? [] : patchLines(call.output) ?? []

    if !patch.isEmpty {
      let shown = capped(patch, id: id)
      blocks.append(.diff(shown.lines, file: toolPath(name, input: input).map { URL(filePath: $0).lastPathComponent }))
      blocks += shown.trailer
    } else if !result.isEmpty {
      let shown = capped(result.components(separatedBy: "\n"), id: id)
      blocks.append(.output(shown.lines.joined(separator: "\n"), language: codeLanguage(ofOutput: result)))
      blocks += shown.trailer
    }

    return blocks
  }

  /// A tool's input in full, up to the most lines and line length an unfolded output shows, so a huge heredoc or argument cannot stall the render.
  private func bounded(_ text: String) -> (text: String, trailer: [DetailBlock]) {
    let lines = text.components(separatedBy: "\n")
    let shown = lines.prefix(Self.mostLines).map { $0.count > 2000 ? String($0.prefix(2000)) + "\u{2026}" : $0 }
    let trailer: [DetailBlock] = lines.count > Self.mostLines ? [.note("\((lines.count - Self.mostLines).formatted(.number.locale(locale))) more lines not shown")] : []
    return (shown.joined(separator: "\n"), trailer)
  }

  /// The lines to show of a long output, and the lines under them that say what was left out.
  private func capped(_ lines: [String], id: String) -> (lines: [String], trailer: [DetailBlock]) {
    let isUnfolded = unfolded.contains(id)
    let limit = isUnfolded ? Self.mostLines : Self.cappedLines
    let shown = lines.prefix(limit).map { $0.count > 2000 ? String($0.prefix(2000)) + "\u{2026}" : $0 }
    var trailer: [DetailBlock] = []

    if lines.count > limit, !isUnfolded { trailer.append(.more(id: "\(id)/more", hidden: lines.count - limit)) }

    if lines.count > limit, isUnfolded { trailer.append(.note("\((lines.count - limit).formatted(.number.locale(locale))) more lines not shown")) }

    if lines.count > Self.cappedLines, isUnfolded { trailer.append(.less(id: "\(id)/more")) }

    return (shown, trailer)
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

    return [startedAt.formatted(style), turn.duration.map(durationText), wasStopped ? "Stopped" : nil].compactMap { $0 }.joined(separator: " \u{B7} ")
  }

  /// "0.4s" under ten seconds, "1m 52s" above.
  private func durationText(_ duration: Duration) -> String {
    if duration < .seconds(10) { return duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(locale)) }

    return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow).locale(locale))
  }

  public init() {}
}

/// Matches a finding in a later report to the same finding in an earlier one.
private func findingKey(_ finding: JSONValue) -> String {
  "\(finding["file"]?.string ?? "")|\(finding["short_summary"]?.string ?? finding["summary"]?.string ?? "")"
}

extension String {
  /// The desktop app wraps pasted text in `<pasted_content id="...">` and repeats the id on the closing tag.
  public var withoutPasteTags: String { replacing(/<\/?pasted[_-]content(?:\s[^>]*)?>\n?/, with: "") }

  /// A prompt without what the desktop app does not show of it: notes for Claude, paste tags, a fork's instructions around its
  /// directive, and context sent ahead of it, which closes with its nonce.
  public var unwrappedPrompt: String {
    // A notification that lands mid-turn has no origin, so its tags are dropped here too.
    var prompt = replacing(/<(system-reminder|task-notification|local-command-caveat)>[\s\S]*?<\/\1>/, with: "").withoutPasteTags

    if let fork = prompt.firstMatch(of: /^\s*<fork-boilerplate>[\s\S]*?<\/fork-boilerplate>\s*(\S[\s\S]*)/) { prompt = String(fork.1.trimmingPrefix("Your directive: ")) }

    if let context = prompt.firstMatch(of: /^\s*<session-context nonce="([0-9A-Za-z_-]{1,64})">/), let end = prompt.range(of: "</session-context nonce=\"\(context.1)\">", range: context.range.upperBound..<prompt.endIndex) {
      prompt = String(prompt[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return prompt
  }

  /// A prompt's lines as plain text for a list: a command run from the prompt as the command or its output, a slash command as typed,
  /// and a session mention as its title. Code fence lines are left out.
  public var promptLines: [String] {
    let prompt = unwrappedPrompt
    var text = prompt

    if let run = ShellRun(prompt: prompt) {
      text = run.command ?? run.output
    } else if let name = prompt.firstMatch(of: /<command-name>([^<]*)<\/command-name>/) {
      text = [String(name.1), prompt.firstMatch(of: /<command-args>([\s\S]*?)<\/command-args>/).map { String($0.1) } ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    let lines = text.replacing(/@\[([^\]\[\n]{1,120})\]/) { "@" + $0.1 }.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("~~~") }
  }

  /// The CLI wraps an output too large to keep whole in `<persisted-output>` or `<truncated-output>`, around a note and a preview;
  /// the desktop app shows what is inside.
  public var unwrappingOutput: String {
    guard let match = firstMatch(of: /^<(persisted-output|truncated-output)>\n([\s\S]*?)\n?<\/\1>\s*$/) else { return self }

    return String(match.2)
  }
}

/// The desktop app's tool that runs a command in its terminal, whose row and detail read like Bash's.
private let terminalRun = "mcp__terminal__run_in_terminal"


/// A reply's fenced code blocks: each block's code, trimmed, and where its closing fence line ends.
public func fencedBlocks(_ text: String) -> [(code: String, end: String.Index)] {
  var blocks: [(code: String, end: String.Index)] = []
  var fence: Substring?
  var lines: [Substring] = []
  var start = text.startIndex

  while start < text.endIndex {
    let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
    let line = text[start..<end]
    let trimmed = line.drop { $0 == " " }
    let marker = trimmed.prefix { $0 == "`" || $0 == "~" }

    if let open = fence {
      if marker.count >= open.count, marker.first == open.first, trimmed.dropFirst(marker.count).allSatisfy(\.isWhitespace) {
        blocks.append((lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), end))
        fence = nil
      } else {
        lines.append(line)
      }
    } else if marker.count >= 3, Set(marker).count == 1 {
      fence = marker
      lines = []
    }

    start = end < text.endIndex ? text.index(after: end) : end
  }

  return blocks
}

extension Transcript {
  /// Where forks of a finished turn end, as message uuids the CLI's `--resume-session-at` takes: `before`, the last message ahead of
  /// the turn's prompt, for sending the prompt again edited; `after`, the turn's last message, for going on from its reply.
  /// Only main-thread prompts and replies count, because result frames and subagents' messages are not in the session's chain.
  public func forkPoints(of turnId: Int) -> (before: String?, after: String?) {
    guard let turn = turns.first(where: { $0.id == turnId }), turn.status != .running else { return (nil, nil) }

    let chain = { (message: Message) -> String? in
      guard message.raw["parent_tool_use_id"]?.string == nil else { return nil }

      switch message.kind {
      case .user, .assistant: return message.uuid
      default: return nil
      }
    }

    return (messages[..<turn.messageRange.lowerBound].reversed().lazy.compactMap(chain).first, messages[turn.messageRange].reversed().lazy.compactMap(chain).first)
  }
}
