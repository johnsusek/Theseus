import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Turns a transcript into elements a range of turns at a time: the whole conversation, or through a lens only one kind of thing it did.
/// Finished turns are kept between calls, so a streaming reply rebuilds only the last turn.
public struct TranscriptBuilder {
  /// Changing it forgets the rows the user opened or closed.
  public var level: TranscriptLevel {
    get { turnBuilder.level }
    set {
      turnBuilder.level = newValue
      turnBuilder.toggled = []
      forget()
    }
  }

  /// What of each turn the builder shows.
  public let lens: TranscriptLens

  /// The next-step cards the user closed, which stay closed in the lens shown next.
  public var dismissed: Set<String> {
    get { turnBuilder.dismissed }
    set {
      turnBuilder.dismissed = newValue
      forget()
    }
  }

  private var turnBuilder: any TurnBuilding
  private let calendar: Calendar
  private let turnCache = KeyedMemo<Int, TurnKey, CachedTurn>()
  private var tail: Tail?

  /// Builds the whole conversation, or through another `lens` only one kind of thing its turns did. A lens checks the files it names
  /// with `fileExists`; tests pass their own.
  public init(lens: TranscriptLens = .transcript, calendar: Calendar = .current, locale: Locale = .current, fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) {
    if lens == .transcript {
      turnBuilder = ConversationBuilder(calendar: calendar, locale: locale)
    } else {
      turnBuilder = LensBuilder(lens, locale: locale, fileExists: fileExists)
    }

    self.lens = lens
    self.calendar = calendar
  }

  /// Forgets every built turn and everything they were built from, so the next call builds them all again.
  public mutating func discardCache() { forget(everything: true) }

  /// Forgets the turns built, which a new level or a toggled row changes. `everything` also forgets the rows, details, prose and files
  /// the turns were built from, which otherwise stay while their keys hold.
  private mutating func forget(everything: Bool = false) {
    turnCache.removeAll()
    tail?.groups = nil
    guard everything else { return }

    tail = nil

    for memo in turnBuilder.memos { memo.removeAll() }
  }

  struct AgentState: Equatable {
    var status: ClaudeTask.Status
    /// A background agent runs on only while the session's process does.
    var isLive: Bool
    var usage: ClaudeTask.Usage?
    var summary: String?

    init?(_ task: ClaudeTask?, isLive: Bool) {
      guard let task else { return nil }

      status = task.status
      self.isLive = isLive
      usage = task.usage
      summary = task.summary
    }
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
    /// Calls whose background command ran when the turn was built, whose detail links to its output until it stops.
    var shellIds: [String] = []
    /// Outcomes read from other reports, including findings that have no outcome yet.
    var findingOutcomes: [String: String?] = [:]
    /// Whether each agent a background-agent notice names had handed back its report, which decides what the notice's row opens.
    var noticeHandbacks: [String: Bool] = [:]
    /// The turn's last group shows the activity, so the activity line is left out.
    var showsActivity = false
    /// The linked files a Files lens turn lists, which a later edit, show or send takes off.
    var linked: [String] = []
  }

  /// The running turn's groups by their entry range, which identifies a group while the turn's committed frames stay fixed, kept while
  /// the activity they show holds.
  typealias RunningGroups = KeyedMemo<Range<Int>, Activity?, [TranscriptElement]>

  /// What a turn shows ahead of its items: an element of its own, or an entry that folds with the turn's first calls.
  enum Opening {
    case element(TranscriptElement)
    case entry(ConversationBuilder.Entry)
  }

  /// The turns after the history already built: the running turn, with what was worked out for it, and what follows it.
  struct Tail {
    var firstTurn: Int
    var lastTurn: Int
    var reachesEnd: Bool
    var historyAnalysis: Analysis?
    var prefixCount: Int
    var running: Turn?
    var opening: Opening?
    var groups: RunningGroups?
    var promptExpanded: Bool
    var context: Context
    var placed: Set<String>
    var isQueuedBehind: Bool
    var working: Int
  }

  /// Opens or closes a row or group, shows or hides the rest of a capped output or a long prompt, or closes a next-step card.
  public mutating func toggle(_ id: String) {
    turnBuilder.toggle(id)
    forget()
  }

  /// How many turns come before the first one built.
  public var unloadedTurnCount: Int { tail?.firstTurn ?? 0 }

  /// Builds the turns from `firstTurn` up to `lastTurn`, or through the last turn when nil, as a new visible range. Out-of-range
  /// bounds are clamped to the transcript.
  public mutating func elements(for input: TranscriptInput, startingAt firstTurn: Int = 0, endingBefore lastTurn: Int? = nil) -> [TranscriptElement] {
    let turns = input.transcript.turns
    let firstTurn = min(max(0, firstTurn), max(0, turns.count - 1))
    let lastTurn = min(max(firstTurn, lastTurn ?? turns.count), turns.count)
    let analysis = Analysis(input, files: turnBuilder.fileIndex(of: input.transcript, folder: input.folder))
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

    let opening = running.flatMap { turnBuilder.opening(of: $0, context: context) }
    let promptExpanded = running.map { turnBuilder.unfolded.contains("\($0.id)/prompt") } ?? false
    let groups = running != nil && turnBuilder.groupsCalls ? RunningGroups() : nil
    let previousCount = previous?.prefixCount ?? 0
    let tail = Tail(firstTurn: firstTurn, lastTurn: range.upperBound, reachesEnd: reachesEnd, historyAnalysis: firstTurn > 0 || !reachesEnd ? analysis : nil, prefixCount: previousCount + elements.count, running: running, opening: opening, groups: groups, promptExpanded: promptExpanded, context: context, placed: placed, isQueuedBehind: analysis.isQueuedBehind, working: analysis.working)
    self.tail = tail

    if firstTurn == 0, previousCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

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
      let built = turnCache.value(turn.id, key: key, isCurrent: { isCurrent($0, context: context) }) {
        let built = turnBuilder.buildTurn(turn, opening: turnBuilder.opening(of: turn, context: context), streaming: [], context: context, groups: nil)
        return CachedTurn(agents: built.agentIds.map { AgentState(context.agents[$0], isLive: context.isLive) }, built: built)
      }.built

      elements += built.elements
      placed.formUnion(built.placed)
    }

    return (elements, placed)
  }

  /// A stream update can only change the running turn and the elements after it.
  public func streamingElements(for input: TranscriptInput) -> (start: Int, elements: [TranscriptElement])? {
    tail.map { ($0.prefixCount, tailElements(for: input, tail: $0)) }
  }

  /// The running turn and what follows it, flush with the top when nothing comes before them.
  private func tailElements(for input: TranscriptInput, tail: Tail) -> [TranscriptElement] {
    var elements = turnBuilder.tailElements(for: input, tail: tail)

    if tail.firstTurn == 0, tail.prefixCount == 0, !elements.isEmpty { elements[0].spacing = 0 }

    return elements
  }

  /// Agents, late tool results and review outcomes can change without changing a kept turn's frames.
  private func isCurrent(_ cached: CachedTurn, context: Context) -> Bool {
    cached.built.agentIds.map { AgentState(context.agents[$0], isLive: context.isLive) } == cached.agents
      && cached.built.openCallIds.allSatisfy { context.transcript.toolCall($0)?.result == nil }
      && cached.built.shellIds.allSatisfy { context.runsShell($0) }
      && cached.built.findingOutcomes.allSatisfy { context.outcomes[$0.key] == $0.value }
      && cached.built.noticeHandbacks.allSatisfy { context.handedBack.contains($0.key) == $0.value }
      && cached.built.linked.allSatisfy { !context.files.touched.contains($0) }
  }
}

/// What builds a turn's elements for a `TranscriptBuilder`: the conversation's builder or a lens's. Both share the row and
/// detail functions in the extensions on this protocol, which read the level, the rows toggled and the outputs unfolded.
protocol TurnBuilding {
  var level: TranscriptLevel { get set }
  /// Rows and groups the user opened or closed against what the level shows, and the prompts' `<details>` blocks and recaps they opened.
  var toggled: Set<String> { get set }
  /// Tool calls whose capped output is shown in full, and long prompts shown in full.
  var unfolded: Set<String> { get set }
  /// Next-step cards the user closed.
  var dismissed: Set<String> { get set }
  var locale: Locale { get }
  /// Built rows and details by call, so the running turn, rebuilt every frame, redoes only calls whose state moved.
  var calls: CallCache { get }
  /// Whether runs of calls fold into groups, which the running turn keeps between frames.
  var groupsCalls: Bool { get }
  /// The unchanged lines a diff keeps around each change, or nil for all of them.
  var diffContext: Int? { get }

  /// What `TranscriptBuilder.discardCache()` forgets besides the turns.
  var memos: [any Forgetting] { get }

  mutating func toggle(_ id: String)
  /// The files the turns name, which only the Files lens reads.
  mutating func fileIndex(of transcript: Transcript, folder: URL?) -> LinkedFileCache.Index
  func opening(of turn: Turn, context: TranscriptBuilder.Context) -> TranscriptBuilder.Opening?
  func buildTurn(_ turn: Turn, opening: TranscriptBuilder.Opening?, streaming: [StreamingMessage.Block], context: TranscriptBuilder.Context, groups: TranscriptBuilder.RunningGroups?) -> TranscriptBuilder.BuiltTurn
  /// The running turn and what follows it.
  func tailElements(for input: TranscriptInput, tail: TranscriptBuilder.Tail) -> [TranscriptElement]
}

extension TurnBuilding {
  typealias Context = TranscriptBuilder.Context
  typealias BuiltTurn = TranscriptBuilder.BuiltTurn
  typealias AgentState = TranscriptBuilder.AgentState
  typealias Opening = TranscriptBuilder.Opening
  typealias RunningGroups = TranscriptBuilder.RunningGroups
  typealias TurnLayout = TranscriptBuilder.TurnLayout

  /// Opens or closes a row or group, or shows or hides the rest of a capped output or a long prompt.
  mutating func toggleRow(_ id: String) {
    if id.hasSuffix("/more") {
      unfolded.formSymmetricDifference([String(id.dropLast(5))])
    } else {
      toggled.formSymmetricDifference([id])
    }
  }

  /// A row with rows of its own opens from Verbose up, any other row only at Everything, and a click flips either.
  func isOpen(_ id: String, hasRows: Bool = false) -> Bool {
    let opensAtLevel = level == .everything || (hasRows && level == .verbose)
    return opensAtLevel != toggled.contains(id)
  }

  /// The turn's prompt is its first echoed message, and its attached files' paths are kept under that message's uuid.
  func attachedPaths(of turn: Turn, context: Context) -> [String] {
    context.transcript.messages[turn.messageRange].first(where: \.isReplay)?.uuid.flatMap { context.attachedPaths[$0] } ?? []
  }

  /// "0.4s" under ten seconds, "1m 52s" above.
  func durationText(_ duration: Duration) -> String {
    if duration < .seconds(10) { return duration.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(locale)) }

    return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow).locale(locale))
  }
}
