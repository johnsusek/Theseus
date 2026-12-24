import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// One tool call as a sentence.
public struct ToolRow: Equatable {
  /// Where the call stands, which sets the row's mark and color.
  public enum State: Equatable {
    /// `stopped` is a call that got no result before its turn ended. `failed` ran and reported an error; `notDone` never did its
    /// work, because it was denied or its tool refused it, and its verb says so.
    case running, waiting, completed, failed, notDone, stopped
  }

  /// The tool call's id, which a click toggles.
  public var id: String
  /// The sentence's verb, such as "Read" or "Ran".
  public var verb: String
  /// What the call acted on, such as a file name or a command.
  public var target: String
  /// Gray text after the target: an agent's type and usage, and the duration in an Everything transcript.
  public var note = ""
  /// Lines the call added.
  public var added = 0
  /// Lines the call removed.
  public var removed = 0
  /// Where the call stands.
  public var state = State.completed
  /// The row shows its detail under it.
  public var isExpanded = false
  /// An agent's row opens nothing in place; a click shows its subagent's conversation. A row with a `file` and nothing to open
  /// shows that file in the Viewer when clicked.
  public var opens = true
  /// The Agent call whose subagent a click shows.
  public var agent: String?
  /// Shown while the pointer rests on the row, such as a file's full path; empty for none.
  public var tooltip = ""
  /// The row's context menu Copy item; nil for none.
  public var copy: CopySource?
  /// The file the row's call showed the user, which the row's menu shows again in the Viewer.
  public var file: String?
  /// Images the call returned, drawn small at the row's right edge.
  public var thumbnails: [Thumbnail] = []

  /// Makes a row; any field left out takes its default.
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
  /// Unique within the transcript, made from the call's id.
  public var id: String
  /// The image's encoded bytes.
  public var data: Data

  public static func == (lhs: Thumbnail, rhs: Thumbnail) -> Bool { lhs.id == rhs.id }

  /// Makes a thumbnail from encoded image bytes.
  public init(id: String, data: Data) {
    self.id = id
    self.data = data
  }
}

/// A run of finished tool calls as one sentence.
public struct GroupRow: Equatable {
  /// The element's id, which a click toggles.
  public var id: String
  /// The sentence, such as "Read 3 files, ran a command".
  public var summary: String
  /// The file a summary names at its end, "read quit-s.png", drawn as a row's target rather than gray.
  public var file = ""
  /// Lines the group's calls added.
  public var added = 0
  /// Lines the group's calls removed.
  public var removed = 0
  /// The group shows its calls' rows under it.
  public var isExpanded = false
  /// The running turn's last run of calls reads as what the turn is doing, with its timer, until the turn moves on.
  public var activity: Activity?
  /// Images the group's calls returned, drawn small at the row's right edge.
  public var thumbnails: [Thumbnail] = []

  /// Makes a group row; any field left out takes its default.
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

/// What a context menu's Copy item puts on the pasteboard.
public struct CopySource: Equatable {
  /// The menu item's title, such as "Copy Path".
  public let title: String
  /// What the item copies.
  public let text: String

  /// Makes a Copy item.
  public init(title: String, text: String) {
    self.title = title
    self.text = text
  }
}

/// A piece of what an expanded tool row shows under it.
public enum DetailBlock: Equatable {
  /// The command a call ran, as typed.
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
  /// A line under an unfolded output that folds it back to its first lines when clicked.
  case less(id: String)
  /// A line of plain text, such as how many lines are not shown.
  case note(String)
  /// Open in Terminal, linking to `shellLinkScheme` and the call's id.
  case openShell(URL)
}

/// Where a row or its detail sits in an expanded group's bordered list.
public struct BoxSlot: Equatable {
  /// The element opens the box, so it draws the top border.
  public var isFirst = false
  /// The element closes the box, so it draws the bottom border.
  public var isLast = false

  /// Makes a slot in the middle of the box unless told otherwise.
  public init(isFirst: Bool = false, isLast: Bool = false) {
    self.isFirst = isFirst
    self.isLast = isLast
  }
}

/// The versions of a prompt sent more than once from the same point: their uuids in the order they were sent, and the place of the one shown.
public struct PromptVersions: Equatable {
  /// The versions' uuids, oldest first.
  public let ids: [String]
  /// The place in `ids` of the version shown.
  public let index: Int

  /// Makes the versions list.
  public init(ids: [String], index: Int) {
    self.ids = ids
    self.index = index
  }
}

/// One piece of the transcript. The text view holds each element's text in order,
/// and replaces only the elements that changed.
public struct TranscriptElement: Equatable, Identifiable {
  /// What the element shows.
  public enum Kind: Equatable {
    /// A prompt's text, the images pasted into it and the other files attached to it. With files, `source` is the prompt as it was
    /// sent, their paths on a line ahead of the text. A long one shows only its start until it is expanded.
    case prompt(String, images: [Thumbnail], files: [URL] = [], source: String? = nil, isExpanded: Bool = false)
    /// A turn something other than a person started, or a line about the conversation itself, such as its compaction, with no `source`.
    /// With an `action`, the link follows the text under that title; without one, the text is the link. A warning stands out from the
    /// gray notices, in full.
    case notice(symbol: String, text: String, source: String, link: URL? = nil, action: String? = nil, isWarning: Bool = false)
    /// Markdown.
    case reply(String)
    /// A thinking block's text, which reads as prose like a reply.
    case thought(String)
    /// What the running turn is doing, and when it started.
    case activity(text: String, since: Date)
    /// One tool call's row.
    case tool(ToolRow)
    /// A run of finished calls in one row.
    case group(GroupRow)
    /// What an expanded row shows under it.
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
    /// The task list card.
    case tasks([PlanStep])
    /// A gray line under the transcript, "2 subagents working", while agents run on after their turn.
    case status(String)
    /// The card that answers the permission request with this id.
    case permission(requestId: String)
    /// The recap and question a turn ended with, with its reply buttons.
    case nextStep(NextStep)
    /// The line under a finished turn.
    case footer(TurnFooter)
    /// Over a prompt sent more than once from the same point: a menu of its versions.
    case versions(PromptVersions)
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
  /// What the element shows.
  public var kind: Kind
  /// The turn the element belongs to. Sent prompts, the activity line and unplaced requests have none.
  public var turn: Int?
  /// Points of space above.
  public var spacing = 18.0
  /// Where the element sits in a bordered box; nil outside one.
  public var box: BoxSlot?
  /// A reply's markdown as Claude wrote it, which Copy Reply takes because the text shown has links in place of its `<details>` blocks.
  public var source: String?

  /// Makes an element, 18 points below the one before unless `spacing` says otherwise.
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
  /// Where the step stands.
  public enum State: Equatable {
    /// `waiting` is a step whose turn ended while agents it started still run.
    case done, running, waiting, pending
  }

  /// The step's text.
  public var title: String
  /// Where the step stands.
  public var state: State
  /// "2 subagents working" under a waiting step.
  public var note: String?
  /// The session the step was handed to, by its short name, and whether it is still working.
  public var session: (name: String, isWorking: Bool)?

  public static func == (lhs: PlanStep, rhs: PlanStep) -> Bool {
    lhs.title == rhs.title && lhs.state == rhs.state && lhs.note == rhs.note && lhs.session?.name == rhs.session?.name && lhs.session?.isWorking == rhs.session?.isWorking
  }
}

/// One AskUserQuestion question and the answer picked for it.
public struct AnsweredQuestion: Equatable {
  /// The question's text.
  public var question: String
  /// The answer picked; nil when there is none.
  public var answer: String?
}

/// A file SendUserFile sent the user, by its path.
public struct SentFile: Equatable {
  /// The SendUserFile call's id.
  public var id: String
  /// The file's path, as the call gave it.
  public var path: String
}

/// A page `preview_start` opened: its address and the picture of it the call returned.
public struct PageCard: Equatable {
  /// The page's URL, as text.
  public var address: String
  /// The picture of the page; nil when the call returned none.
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
  /// The `show_widget` call's id.
  public var id: String
  /// The widget's name, as the call gave it.
  public var title: String
  /// The HTML fragment or SVG source.
  public var code: String
}

/// A code review's findings: "High effort, 6 findings", then each finding, grouped by file in the order the files first come up.
public struct ReviewCard: Equatable {
  /// The card's first line, such as "High effort, 6 findings".
  public var heading: String
  /// The findings, grouped by file.
  public var findings: [ReviewFinding]

  /// Makes a card.
  public init(heading: String, findings: [ReviewFinding]) {
    self.heading = heading
    self.findings = findings
  }
}

/// One finding on a ``ReviewCard``, which opens to show its detail.
public struct ReviewFinding: Equatable {
  public var id: String
  /// The name of the file the finding is in, without its folder.
  public var file: String
  /// The finding in one line.
  public var title: String
  /// The finding in full, which shows while it is open.
  public var detail: String
  /// The report's `severity` for it; nil when the report gave none.
  public var severity: String?
  /// What was done about it, from this report or a later one: `fixed`, `skipped` or `no_change_needed`.
  public var outcome: String?
  /// The finding shows its detail.
  public var isExpanded = false

  /// Makes a finding, closed unless told otherwise.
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
  /// The time the turn ended and how long it ran.
  public var text: String
  /// The turn's replies, separated by blank lines, which the Copy button copies.
  public var replies: String
}

/// How Theseus refuses a form of several questions when the user types a reply in the prompt instead, ahead of their words.
public let ownWordsPrefix = "The user answered in their own words instead of picking options: "

/// A permission prompt waiting for an answer.
public struct PendingRequest: Equatable {
  /// The control request's id, which the answer goes back under.
  public var requestId: String
  /// The tool call the request asks about, which places its card under the call; nil for a request no call made.
  public var toolUseId: String?

  /// Makes a pending request.
  public init(requestId: String, toolUseId: String? = nil) {
    self.requestId = requestId
    self.toolUseId = toolUseId
  }
}

/// A prompt the app sent that the CLI has not echoed back yet. The echo carries the same uuid.
public struct SentPrompt: Equatable {
  /// The uuid the prompt went out under.
  public var uuid: String
  /// The prompt's text as typed.
  public var text: String
  /// The files, images and pasted text it went with.
  public var attachments: [PromptAttachment] = []

  /// Makes a sent prompt.
  public init(uuid: String, text: String, attachments: [PromptAttachment] = []) {
    self.uuid = uuid
    self.text = text
    self.attachments = attachments
  }
}

/// Everything a ``TranscriptBuilder`` reads to lay out one conversation's transcript.
public struct TranscriptInput {
  /// The session's turns and messages so far.
  public var transcript = Transcript()
  /// The reply the CLI is streaming, not yet part of `transcript`.
  public var streaming: [StreamingMessage.Block] = []
  /// The CLI's task list.
  public var tasks: [TaskItem] = []
  /// Permission requests waiting for an answer.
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
  /// The conversation runs on a model server at a local network address, so a request that finds no route to it was likely refused Local Network access.
  public var isOnLocalNetwork = false
  /// While the CLI's switch to another model holds: its notice's turn item, and the title of the link there that switches back.
  public var switchBack: (itemId: String, title: String)?

  /// Makes an input; any field left out takes its default.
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

/// The running turn's activity line: what it is doing, and when it started, for its timer.
public struct Activity: Equatable {
  /// What the turn is doing, such as "Thinking".
  public var text: String
  /// When the turn started.
  public var since: Date

  /// Makes an activity line.
  public init(text: String, since: Date) {
    self.text = text
    self.since = since
  }
}

/// How much of each turn's tool calls a transcript opens: Verbose opens every row that has rows of its own, Everything opens every row and shows durations.
public enum TranscriptLevel: Int {
  /// The levels, from the fewest rows opened to the most.
  case normal, verbose, everything
}
