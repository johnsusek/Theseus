import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Turns a transcript into elements. Finished turns are kept between calls, so a streaming reply rebuilds only the last turn.
public struct TranscriptBuilder {
  /// Changing it forgets the rows the user opened or closed.
  public var level = TranscriptLevel.normal {
    didSet {
      toggled = []
      cache = [:]
    }
  }
  /// Changing it forgets the rows the user opened or closed.
  public var scope = TranscriptScope.conversation {
    didSet {
      toggled = []
      cache = [:]
      calls.details = [:]
      activityFiles = ActivityFileCache()
    }
  }
  /// Whether a file an Activity entry names still exists, read when its turn is built.
  public var fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
  /// Rows and groups the user opened or closed against what the level shows, and the prompts' `<details>` blocks and recaps they opened.
  public var toggled: Set<String> = [] {
    didSet {
      cache = [:]
      tail?.groups = nil
    }
  }
  /// Tool calls whose capped output is shown in full, and long prompts shown in full.
  public var unfolded: Set<String> = [] {
    didSet {
      cache = [:]
      tail?.groups = nil
    }
  }
  /// Next-step cards the user closed, which show as an earlier turn's question row.
  public var dismissed: Set<String> = [] { didSet { cache = [:] } }
  public let calendar: Calendar
  public let locale: Locale

  private var cache: [Int: CachedTurn] = [:]
  private var tail: Tail?
  private var activityFiles = ActivityFileCache()
  /// Built rows and details by call, so the running turn, rebuilt every frame, redoes only calls whose state moved.
  let calls = CallCache()
  let runningProse = RunningProseCache()

  public mutating func discardCache() {
    cache = [:]
    tail = nil
    activityFiles = ActivityFileCache()
    calls.rows = [:]
    calls.details = [:]
    runningProse.prepare(nil)
  }

  struct AgentState: Equatable {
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
    var layout: TurnLayout
    var pending: [PendingRequest]
    /// A footer names the day unless it is today.
    var today: Date
    /// The title of the switch-back link on a notice in the turn.
    var switchBack: String?
  }

  private struct CachedTurn {
    var key: TurnKey
    var agents: [AgentState?]
    var built: BuiltTurn
  }

  struct BuiltTurn {
    var elements: [TranscriptElement] = []
    /// Requests shown under their tool call.
    var placed: Set<String> = []
    var agentIds: [String] = []
    /// Calls with no result yet. One can still arrive after the turn's own frames have stopped.
    var openCallIds: [String] = []
    /// Outcomes read from other reports, including findings that have no outcome yet.
    var findingOutcomes: [String: String?] = [:]
    /// Whether each agent a background-agent notice names had handed back its report, which decides what the notice's row opens.
    var noticeHandbacks: [String: Bool] = [:]
    /// The turn's last group shows the activity, so the activity line is left out.
    var showsActivity = false
    /// The linked files an Activity turn lists, which a later edit, show or send takes off.
    var linked: [String] = []
  }

  /// A group's entry range identifies it while the turn's committed frames stay fixed.
  final class RunningGroups {
    var entries: [Range<Int>: (activity: Activity?, elements: [TranscriptElement])] = [:]
  }

  private struct Tail {
    var firstTurn: Int
    var lastTurn: Int
    var reachesEnd: Bool
    var historyAnalysis: Analysis?
    var prefixCount: Int
    var running: Turn?
    var opening: Opening?
    var groups: RunningGroups?
    var scope: TranscriptScope
    var promptExpanded: Bool
    var context: Context
    var placed: Set<String>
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

  public var unloadedTurnCount: Int { tail?.firstTurn ?? 0 }

  public mutating func elements(for input: TranscriptInput, startingAt firstTurn: Int = 0, endingBefore lastTurn: Int? = nil) -> [TranscriptElement] {
    let turns = input.transcript.turns
    let firstTurn = min(max(0, firstTurn), max(0, turns.count - 1))
    let lastTurn = min(max(firstTurn, lastTurn ?? turns.count), turns.count)
    let files = scope == .activity ? activityFiles.index(input.transcript, folder: input.folder) : ActivityFileCache.Index()
    let analysis = Analysis(input, files: files)
    return extendHistory(firstTurn..<lastTurn, for: input, analysis: analysis, previous: nil)
  }

  /// Adds newer turns to the visible range. Appending through the end also restores the live tail.
  public mutating func laterElements(for input: TranscriptInput, endingBefore end: Int) -> (start: Int, elements: [TranscriptElement])? {
    guard let tail, !tail.reachesEnd, let analysis = tail.historyAnalysis, end > tail.lastTurn, end <= input.transcript.turns.count else { return nil }

    let elements = extendHistory(tail.lastTurn..<end, for: input, analysis: analysis, previous: tail)
    return (tail.prefixCount, elements)
  }

  private mutating func extendHistory(_ range: Range<Int>, for input: TranscriptInput, analysis: Analysis, previous: Tail?) -> [TranscriptElement] {
    let turns = input.transcript.turns
    let firstTurn = previous?.firstTurn ?? range.lowerBound
    let reachesEnd = range.upperBound == turns.count
    var context = analysis.context
    var running: Turn?

    if reachesEnd, let last = turns.last {
      context.layout = analysis.layout(for: last, next: nil, previousMode: permissionMode(before: turns.count - 1, in: turns))
      if context.layout.isRunning { running = last }
    }

    let end = range.upperBound - (running == nil ? 0 : 1)
    var (elements, placed) = history(in: range.lowerBound..<end, input: input, analysis: analysis)
    if let previous { placed.formUnion(previous.placed) }

    let opening = running.flatMap { self.opening(of: $0, context: context) }
    let promptExpanded = running.map { unfolded.contains("\($0.id)/prompt") } ?? false
    let groups = scope == .conversation && running != nil ? RunningGroups() : nil
    let previousCount = previous?.prefixCount ?? 0
    let tail = Tail(firstTurn: firstTurn, lastTurn: range.upperBound, reachesEnd: reachesEnd, historyAnalysis: firstTurn > 0 || !reachesEnd ? analysis : nil, prefixCount: previousCount + elements.count, running: running, opening: opening, groups: groups, scope: scope, promptExpanded: promptExpanded, context: context, placed: placed, isQueuedBehind: analysis.isQueuedBehind, working: analysis.working)
    self.tail = tail

    if firstTurn == 0, previousCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

    if running == nil && input.streaming.isEmpty { runningProse.prepare(nil) }

    return elements + tailElements(for: input, tail: tail)
  }

  /// Builds only the earlier turns and shifts the index at which streaming updates begin.
  public mutating func earlierElements(_ count: Int, for input: TranscriptInput) -> [TranscriptElement] {
    guard var tail, let analysis = tail.historyAnalysis, count > 0 else { return [] }

    let first = max(0, tail.firstTurn - count)
    var (elements, placed) = history(in: first..<tail.firstTurn, input: input, analysis: analysis)
    tail.firstTurn = first
    tail.prefixCount += elements.count
    tail.placed.formUnion(placed)
    if first == 0, tail.reachesEnd { tail.historyAnalysis = nil }

    self.tail = tail

    if first == 0, !elements.isEmpty { elements[0].spacing = 0 }

    return elements
  }

  private func permissionMode(before index: Int, in turns: [Turn]) -> PermissionMode? {
    turns[..<index].reversed().lazy.compactMap(\.permissionMode).first
  }

  private mutating func history(in range: Range<Int>, input: TranscriptInput, analysis: Analysis) -> ([TranscriptElement], Set<String>) {
    let turns = input.transcript.turns
    let today = calendar.startOfDay(for: .now)
    var context = analysis.context
    var elements: [TranscriptElement] = []
    var placed: Set<String> = []
    var mode = permissionMode(before: range.lowerBound, in: turns)

    for index in range {
      let turn = turns[index]
      let next = index + 1 < turns.count ? turns[index + 1] : nil
      context.layout = analysis.layout(for: turn, next: next, previousMode: mode)
      mode = turn.permissionMode ?? mode

      let pending = input.pending.filter { request in request.toolUseId.map(turn.toolCallIds.contains) == true }
      let switchBack = context.switchBack.flatMap { back in turn.items.contains { $0.id == back.itemId } ? back.title : nil }
      let key = TurnKey(range: turn.messageRange, lastItemId: turn.items.last?.id, status: turn.status, layout: context.layout, pending: pending, today: today, switchBack: switchBack)
      let built: BuiltTurn

      if let cached = cache[turn.id], cached.key == key, isCurrent(cached, context: context) {
        built = cached.built
      } else {
        built = buildTurn(turn, opening: opening(of: turn, context: context), streaming: [], context: context)
        cache[turn.id] = CachedTurn(key: key, agents: built.agentIds.map { agentState(context.agents[$0], isLive: context.isLive) }, built: built)
      }

      elements += built.elements
      placed.formUnion(built.placed)
    }

    return (elements, placed)
  }

  /// A stream update can only change the running turn and the elements after it.
  public func streamingElements(for input: TranscriptInput) -> (start: Int, elements: [TranscriptElement])? {
    tail.map { ($0.prefixCount, tailElements(for: input, tail: $0)) }
  }

  private func tailElements(for input: TranscriptInput, tail: Tail) -> [TranscriptElement] {
    guard tail.reachesEnd else { return [] }

    var context = tail.context
    var elements: [TranscriptElement] = []
    var placed = tail.placed
    var showsActivity = false

    if let turn = tail.running {
      let promptExpanded = unfolded.contains("\(turn.id)/prompt")
      let opening = tail.scope == scope && tail.promptExpanded == promptExpanded ? tail.opening : self.opening(of: turn, context: context)
      let built = buildTurn(turn, opening: opening, streaming: input.streaming, context: context, groups: tail.groups)
      elements += built.elements
      placed.formUnion(built.placed)
      showsActivity = built.showsActivity
    }

    // Activity lists only what turns did, never the prompts, lines and cards under them.
    if scope == .activity {
      if tail.firstTurn == 0, tail.prefixCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

      return elements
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

    if tail.firstTurn == 0, tail.prefixCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

    return elements
  }

  func agentState(_ task: ClaudeTask?, isLive: Bool) -> AgentState? {
    task.map { AgentState(status: $0.status, isLive: isLive, usage: $0.usage, summary: $0.summary) }
  }

  /// Agents, late tool results and review outcomes can change without changing a kept turn's frames.
  private func isCurrent(_ cached: CachedTurn, context: Context) -> Bool {
    cached.built.agentIds.map { agentState(context.agents[$0], isLive: context.isLive) } == cached.agents
      && cached.built.openCallIds.allSatisfy { context.transcript.toolCall($0)?.result == nil }
      && cached.built.findingOutcomes.allSatisfy { context.outcomes[$0.key] == $0.value }
      && cached.built.noticeHandbacks.allSatisfy { context.handedBack.contains($0.key) == $0.value }
      && cached.built.linked.allSatisfy { !context.files.touched.contains($0) }
  }

  public init(calendar: Calendar = .current, locale: Locale = .current) {
    self.calendar = calendar
    self.locale = locale
  }
}
