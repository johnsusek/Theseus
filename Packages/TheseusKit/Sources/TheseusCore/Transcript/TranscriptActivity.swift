import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Builds only what each turn did, for the Activity panel: edits, commands, images, and files shown and linked, never the prompts, lines
/// and cards under them.
public struct ActivityBuilder: TurnBuilding {
  var level = TranscriptLevel.normal
  var toggled: Set<String> = []
  var unfolded: Set<String> = []
  let locale: Locale
  let calls = CallCache()
  let startsAtLatestTurns = false
  let groupsCalls = false
  /// Each change shows with one unchanged line around it.
  let diffContext: Int? = 1
  /// Whether a file an entry names still exists, read when its turn is built.
  private let fileExists: (URL) -> Bool
  private var files = ActivityFileCache()
  var memos: [any Forgetting] { [calls.rows, calls.details, files.turns] }

  /// Makes a builder that formats with `locale` and checks files with `fileExists`; tests pass their own.
  public init(locale: Locale = .current, fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) {
    self.locale = locale
    self.fileExists = fileExists
  }

  mutating func toggle(_ id: String) { toggleRow(id) }

  mutating func fileIndex(of transcript: Transcript, folder: URL?) -> ActivityFileCache.Index { files.index(transcript, folder: folder) }

  func opening(of turn: Turn, context: Context) -> Opening? { nil }

  func tailElements(for input: TranscriptInput, tail: TranscriptBuilder.Tail) -> [TranscriptElement] {
    guard tail.reachesEnd, let turn = tail.running else { return [] }

    return buildTurn(turn, opening: nil, streaming: input.streaming, context: tail.context, groups: nil).elements
  }

  /// What a turn did, in the order it did it, under a heading: files attached to its prompts, edits with their diffs, images its calls
  /// returned, files it sent or showed, pages it opened, and files its replies linked. A turn that did none of these has no elements at
  /// all. Commands, calls with no result yet, and calls that failed or were refused are left out.
  func buildTurn(_ turn: Turn, opening: Opening?, streaming: [StreamingMessage.Block], context: Context, groups: RunningGroups?) -> BuiltTurn {
    var built = BuiltTurn()
    // Images calls returned collect into one grid until something the panel shows comes between them.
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
      let images = thumbnails(blocks, id: id)
      let files = paths.map { FilePaths.resolve($0, in: folder) }
      guard !images.isEmpty || !files.isEmpty else { return }

      flushImages()
      add { built.elements.append(TranscriptElement(id: "\(id)/attachments", kind: .attachments(images: images, files: files))) }
    }

    // A subagent's calls list in place of its Agent call, as if the turn had made them.
    func toolCall(_ id: String, in transcript: Transcript) {
      if let agent = context.transcript.agentTranscript(id) {
        if context.agents[id] != nil { built.agentIds.append(id) }

        for case .toolCall(let nested) in agent.turns.flatMap(\.items).map(\.content) { toolCall(nested, in: agent) }

        return
      }

      guard let call = transcript.toolCall(id) else { return }
      guard call.result != nil else { return built.openCallIds.append(id) }
      guard call.status == .completed else { return }

      if let patch = patchLines(call.output), !patch.isEmpty {
        flushImages()
        let path = toolPath(call.kind, input: call.input).map { FilePaths.resolve($0, in: folder).standardizedFileURL }
        let continues = path != nil && lastEdit?.path == path && lastEdit?.count == built.elements.count
        let header = continues ? lastEdit?.header : nil
        add { edit(call, path: path, continues: continues, into: &built, context: context) }

        if let header { built.elements[header].kind = summed(built.elements[header].kind, with: built.elements[built.elements.count - 1].kind) }

        lastEdit = path.map { ($0, built.elements.count, header ?? built.elements.count - 1) }
      } else if call.kind == .sentFile {
        flushImages()
        add { sentFiles(id: id, call: call, into: &built, context: context) }
      } else if call.kind == .page, let page = PageCard(id: id, call: call) {
        flushImages()
        add { built.elements.append(TranscriptElement(id: "\(id)/page", kind: .page(page))) }
      } else if call.kind == .shownFile {
        flushImages()
        add { tool(id: id, name: call.name, input: call.input, kind: call.kind, call: call, into: &built, context: context) }
      } else {
        images += thumbnails(call.result ?? [], id: id)
      }
    }

    if let run = turn.promptKind?.shell {
      add { built.elements.append(TranscriptElement(id: "\(turn.id)/shell", kind: .shell(command: run.command, output: run.output))) }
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
          flushImages()
          let row = ToolRow(id: "\(turn.id)/linked:\(path)", verb: linkedVerb, target: url.lastPathComponent, opens: false, tooltip: path, copy: CopySource(title: String(localized: .transcriptCopyPath), text: path), file: path)
          add { built.elements.append(TranscriptElement(id: row.id, kind: .tool(row))) }
        }
      case .prompt(let blocks, let origin, let handback, _):
        guard handback == nil, origin != "task_notification" else { break }

        attachments(blocks, id: "\(turn.id)/\(index)", paths: context.attachedPaths[item.messageId] ?? [])
      case .toolCall(let id):
        toolCall(id, in: context.transcript)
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

  /// An edit's diff under the file's name, which links the file at its first changed line while it exists and gives the lines added and
  /// removed. An edit that `continues` the one just before it, to the same file, leaves the name out.
  private func edit(_ call: ToolCall, path: URL?, continues: Bool, into built: inout BuiltTurn, context: Context) {
    let row = row(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call, context: context)
    let line = call.output?["structuredPatch"]?.array?.first?["newStart"]?.int ?? 1
    let link = path.flatMap { fileExists($0) ? URL(filePath: $0.path + ":\(line)") : nil }
    let detail = toolDetail(id: call.id, name: call.name, input: call.input, kind: call.kind, call: call).map { block -> DetailBlock in
      guard case .diff(let lines, let file, _, _, _) = block else { return block }

      return .diff(lines, file: continues ? nil : file, link: link, added: row.added, removed: row.removed)
    }

    built.elements.append(TranscriptElement(id: call.id, kind: .detail(detail)))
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
