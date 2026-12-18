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
  /// A link on the target, such as an edited file at its first changed line, which a click opens instead of toggling the row.
  public var link: URL?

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
    let decode = { (text: String) in entities.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }.trimmingCharacters(in: .whitespacesAndNewlines) }
    command = match.1.map { decode(String($0)) }
    let failed = match.4.flatMap { Int($0) }.flatMap { $0 == 0 ? nil : "Exit code \($0)" }
    output = ([match.2, match.3].compactMap { $0 }.map { decode(String($0).unwrappingOutput) } + [failed].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: "\n")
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
  /// The name links to `link` and is followed by the `added` and `removed` line counts when they are not zero.
  case diff([String], file: String? = nil, link: URL? = nil, added: Int = 0, removed: Int = 0)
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
    /// An Activity turn's one-line heading: its prompt's first line and when it started. A click shows the turn in the conversation.
    case heading(String, date: Date?)
    /// The images and files attached to a prompt, without its text.
    case attachments(images: [Thumbnail], files: [URL])
    /// Images tool calls returned with nothing shown between them, in one grid without their calls' rows.
    case gallery([Thumbnail])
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

/// The model's `wrap_up` call, which the transcript draws as a card under its turn instead of a tool row.
public let wrapUpToolName = "mcp__theseus__wrap_up"

/// The tool that opens a page for the user in the Viewer, which gets a card above the calls it ran with.
public let previewToolName = "mcp__Claude_Browser__preview_start"

/// The desktop app's tool that draws HTML or SVG in the conversation, which the transcript draws in place of its row.
public let widgetToolName = "mcp__visualize__show_widget"
/// How Theseus refuses a form of several questions when the user types a reply in the prompt instead, ahead of their words.
public let ownWordsPrefix = "The user answered in their own words instead of picking options: "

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

/// What a builder lists: the whole conversation, or only what it did (edits, commands, images, files shown and linked) for the Activity panel.
public enum TranscriptScope {
  case conversation, activity
}
