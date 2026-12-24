import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Builds one kind of thing each turn did, for a transcript lens: its diffs, its images, the commands it ran, or the files it was given,
/// sent, showed and linked. Prompts, replies and the other calls' rows are left out; the cards that wait for an answer are not.
struct LensBuilder: TurnBuilding {
  let lens: TranscriptLens
  var level = TranscriptLevel.normal
  var toggled: Set<String> = []
  var unfolded: Set<String> = []
  /// Next-step cards the user closed.
  var dismissed: Set<String> = []
  let locale: Locale
  let calls = CallCache()
  let groupsCalls = false
  /// Each change shows with one unchanged line around it.
  let diffContext: Int? = 1
  /// Whether a file an entry names still exists, read when its turn is built.
  private let fileExists: (URL) -> Bool
  private var files = LinkedFileCache()
  var memos: [any Forgetting] { [calls.rows, calls.details, files.turns] }

  init(_ lens: TranscriptLens, locale: Locale, fileExists: @escaping (URL) -> Bool) {
    self.lens = lens
    self.locale = locale
    self.fileExists = fileExists
  }

  /// A next-step card's id closes it; any other id opens or closes a row.
  mutating func toggle(_ id: String) {
    guard id.hasSuffix("/next") else { return toggleRow(id) }

    dismissed.formSymmetricDifference([id])
  }

  /// Only the Files lens lists the files replies link.
  mutating func fileIndex(of transcript: Transcript, folder: URL?) -> LinkedFileCache.Index {
    lens == .files ? files.index(transcript, folder: folder) : LinkedFileCache.Index()
  }

  func opening(of turn: Turn, context: Context) -> Opening? { nil }

  /// The running turn, then what needs the user whatever the lens: the latest turn's next-step card, the line that says what the turn
  /// is doing, and every request waiting for an answer.
  func tailElements(for input: TranscriptInput, tail: TranscriptBuilder.Tail) -> [TranscriptElement] {
    guard tail.reachesEnd else { return [] }

    var elements = tail.running.map { buildTurn($0, opening: nil, streaming: input.streaming, context: tail.context, groups: nil).elements } ?? []

    if let last = input.transcript.turns.last, tail.context.layout.isLatest, !dismissed.contains("\(last.id)/next"), let step = nextStep(of: last, in: input.transcript), step.ask != nil || !step.actions.isEmpty {
      elements.append(TranscriptElement(id: "\(last.id)/next", kind: .nextStep(step), turn: last.id))
    }

    if let activity = input.activity { elements.append(TranscriptElement(id: "activity", kind: .activity(text: activity.text, since: activity.since))) }

    if tail.working > 0 { elements.append(TranscriptElement(id: "working", kind: .status(subagentsWorking(tail.working)), spacing: 30)) }

    for request in input.pending {
      elements.append(TranscriptElement(id: "permission/\(request.requestId)", kind: .permission(requestId: request.requestId)))
    }

    return elements
  }

  /// What the lens shows of a turn, in the order the turn did it, under a heading. A turn with nothing for the lens has no elements at
  /// all. A subagent's calls list in place of its Agent call. Calls that failed, were refused or have no result yet are left out, except
  /// in Commands, which lists a command from when it starts and says when it failed.
  func buildTurn(_ turn: Turn, opening: Opening?, streaming: [StreamingMessage.Block], context: Context, groups: RunningGroups?) -> BuiltTurn {
    var built = BuiltTurn()
    // Images collect into one grid until something else the lens shows comes between them.
    var images: [Thumbnail] = []
    var linked: Set<String> = []
    // The file the last edit changed, the element count after it and the element naming the file, so an edit to the same file with
    // nothing listed between leaves out its name and adds its lines to that element's counts.
    var lastEdit: (path: URL, count: Int, header: Int)?
    let folder = context.folder ?? URL(filePath: "/")

    func add(_ elements: () -> Void) {
      let start = built.elements.count
      elements()

      if start < built.elements.count { built.elements[start].spacing = 10 }
    }

    func flushImages() {
      guard let first = images.first else { return }

      add { built.elements.append(TranscriptElement(id: "\(first.id)/gallery", kind: .gallery(images))) }
      images = []
    }

    func attachments(_ blocks: [ContentBlock], id: String, paths: [String]) {
      if lens == .images { images += thumbnails(blocks, id: id) }

      guard lens == .files, !paths.isEmpty else { return }

      add { built.elements.append(TranscriptElement(id: "\(id)/attachments", kind: .attachments(images: [], files: paths.map { FilePaths.resolve($0, in: folder) }))) }
    }

    func edit(_ call: ToolCall) {
      guard let patch = patchLines(call.output), !patch.isEmpty else { return }

      let path = toolPath(call.kind, input: call.input).map { FilePaths.resolve($0, in: folder).standardizedFileURL }
      let continues = path != nil && lastEdit?.path == path && lastEdit?.count == built.elements.count
      let header = continues ? lastEdit?.header : nil
      add { built.elements.append(diff(of: call, path: path, continues: continues, context: context)) }

      if let header { built.elements[header].kind = summed(built.elements[header].kind, with: built.elements[built.elements.count - 1].kind) }

      lastEdit = path.map { ($0, built.elements.count, header ?? built.elements.count - 1) }
    }

    // Claude's own sent images show among the images, and every other sent file among the files.
    func sent(_ call: ToolCall) {
      var files = BuiltTurn()
      sentFiles(id: call.id, call: call, into: &files, context: context)
      let kept = files.elements.filter { element in
        if case .image = element.kind { lens == .images } else { lens == .files }
      }
      guard !kept.isEmpty else { return }

      flushImages()
      add { built.elements += kept }
    }

    func toolCall(_ id: String, in transcript: Transcript, context: Context) {
      if let agent = context.transcript.agentTranscript(id) {
        var working = context

        // A background agent works on after its turn ends, so its calls run for as long as it does and stop when it does.
        if let task = context.agents[id] {
          built.agentIds.append(id)
          working.layout.isRunning = task.status.isActive && (context.layout.isRunning || task.isBackground && context.isLive)
        }

        for case .toolCall(let nested) in agent.turns.flatMap(\.items).map(\.content) { toolCall(nested, in: agent, context: working) }

        return
      }

      guard let call = transcript.toolCall(id) else { return }

      if call.result == nil { built.openCallIds.append(id) }

      if lens == .commands { return add { built.elements += command(call, context: context) } }

      guard call.result != nil, call.status == .completed else { return }

      switch (lens, call.kind) {
      case (.diffs, _): edit(call)
      case (.images, .sentFile), (.files, .sentFile): sent(call)
      case (.images, _): images += thumbnails(call.result ?? [], id: id)
      case (.files, .page):
        guard let page = PageCard(id: id, call: call) else { return }

        add { built.elements.append(TranscriptElement(id: "\(id)/page", kind: .page(page))) }
      case (.files, .shownFile):
        add { tool(id: id, name: call.name, input: call.input, kind: call.kind, call: call, into: &built, context: context) }
      default: break
      }
    }

    if let run = turn.promptKind?.shell {
      if lens == .commands, let command = run.command { add { built.elements.append(TranscriptElement(id: "\(turn.id)/shell", kind: .detail([.command("! " + command)]))) } }
    } else if let prompt = turn.prompt, turn.handback == nil, turn.origin != "task_notification" {
      attachments(prompt, id: "\(turn.id)/prompt", paths: attachedPaths(of: turn, context: context))
    }

    for (index, item) in turn.items.enumerated() {
      switch item.content {
      case .text:
        for url in context.files.links[turn.id]?[index] ?? [] {
          let path = url.standardizedFileURL.path
          guard context.files.firstLinks[path] == turn.id, !context.files.touched.contains(path), !linked.contains(path), fileExists(url) else { continue }

          linked.insert(path)
          built.linked.append(path)
          let row = ToolRow(id: "\(turn.id)/linked:\(path)", verb: linkedVerb, target: url.lastPathComponent, opens: false, tooltip: path, copy: CopySource(title: String(localized: .transcriptCopyPath), text: path), file: path)
          add { built.elements.append(TranscriptElement(id: row.id, kind: .tool(row))) }
        }
      case .prompt(let blocks, let origin, let handback, _):
        guard handback == nil, origin != "task_notification" else { break }

        attachments(blocks, id: "\(turn.id)/\(index)", paths: context.attachedPaths[item.messageId] ?? [])
      case .toolCall(let id):
        toolCall(id, in: context.transcript, context: context)
      default:
        break
      }
    }

    flushImages()
    guard !built.elements.isEmpty else { return built }

    built.elements.insert(TranscriptElement(id: "\(turn.id)/heading", kind: .heading(heading(of: turn, context: context), date: turn.startedAt), spacing: 30), at: 0)

    for index in built.elements.indices { built.elements[index].turn = turn.id }

    return built
  }

  /// A command Claude ran or is running, as typed, with a line under one that failed, was not run or was stopped.
  private func command(_ call: ToolCall, context: Context) -> [TranscriptElement] {
    guard [.shell, .terminal].contains(call.kind), call.input["command"]?.string != nil else { return [] }

    var blocks = Array(toolDetail(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call).prefix { block in
      switch block {
      case .command, .note: true
      default: false
      }
    })

    switch row(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call, context: context).state {
    case .failed: blocks.append(.note(String(localized: .transcriptCommandFailed)))
    case .notDone: blocks.append(.note(String(localized: .transcriptCommandNotRun)))
    case .stopped: blocks.append(.note(String(localized: .transcriptCommandStopped)))
    case .running, .waiting, .completed: break
    }

    return [TranscriptElement(id: call.id, kind: .detail(blocks))]
  }

  /// An edit's diff under the file's name, which links the file at its first changed line while it exists and gives the lines added and
  /// removed. An edit that `continues` the one just before it, to the same file, leaves the name out.
  private func diff(of call: ToolCall, path: URL?, continues: Bool, context: Context) -> TranscriptElement {
    let row = row(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call, context: context)
    let line = call.output?["structuredPatch"]?.array?.first?["newStart"]?.int ?? 1
    let link = path.flatMap { fileExists($0) ? URL(filePath: $0.path + ":\(line)") : nil }
    let detail = toolDetail(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call).map { block -> DetailBlock in
      guard case .diff(let lines, let file, _, _, _) = block else { return block }

      return .diff(lines, file: continues ? nil : file, link: link, added: row.added, removed: row.removed)
    }

    return TranscriptElement(id: call.id, kind: .detail(detail))
  }

  /// The `header` edit's detail with the lines `next` added and removed counted in its diff.
  private func summed(_ header: TranscriptElement.Kind, with next: TranscriptElement.Kind) -> TranscriptElement.Kind {
    guard case .detail(var blocks) = header, case .detail(let nextBlocks) = next else { return header }
    guard let index = blocks.firstIndex(where: { if case .diff = $0 { true } else { false } }) else { return header }
    guard case .diff(let lines, let file, let link, let added, let removed) = blocks[index] else { return header }
    guard case .diff(_, _, _, let moreAdded, let moreRemoved)? = nextBlocks.first(where: { if case .diff = $0 { true } else { false } }) else { return header }

    blocks[index] = .diff(lines, file: file, link: link, added: added + moreAdded, removed: removed + moreRemoved)
    return .detail(blocks)
  }

  /// The first line of the turn's prompt, the command a user ran, or how a turn something else started reads.
  private func heading(of turn: Turn, context: Context) -> String {
    guard let prompt = turn.prompt?.text, let promptKind = turn.promptKind else { return "" }

    if let run = promptKind.shell { return run.command ?? oneLine(run.output, limit: 120) }

    switch promptElement(prompt, kind: promptKind, images: [], paths: attachedPaths(of: turn, context: context), origin: turn.origin, id: "", folder: context.folder) {
    case .prompt(let text, _, _, _, _)?:
      return text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    case .notice(_, let text, _, _, _, _)?:
      return text
    default:
      let row = messages(id: "", text: prompt, kind: promptKind, handback: turn.handback, context: context).first?.row
      return row.map { [$0.verb, $0.target].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
    }
  }
}
