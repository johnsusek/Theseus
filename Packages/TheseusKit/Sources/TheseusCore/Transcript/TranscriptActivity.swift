import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension TranscriptBuilder {
  /// What a turn did, in the order it did it, under a heading: files attached to its prompts, edits with their diffs, commands, images
  /// its calls returned, files it sent or showed, pages it opened, and files its replies linked. A turn that did none of these has no
  /// elements at all. Calls with no result yet, and calls that failed or were refused, are left out.
  func buildActivityTurn(_ turn: Turn, context: Context) -> BuiltTurn {
    var built = BuiltTurn()
    // Commands with nothing listed between them fold into one group.
    var commands: [Entry] = []
    // Calls that returned images fold into one group, with every image in its grid, until a reply or another call comes between them.
    var images: [Entry] = []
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
      guard !images.isEmpty else { return }

      let run = images
      images = []

      if run.count > 1 { return add { group(run, live: nil, into: &built, context: context) } }

      guard case .tool(let id, let name, let input, let call) = run[0] else { return }

      // The images show under the row, so the call's input stays closed until asked for.
      var row = row(id: id, name: name, input: input, call: call, context: context)
      row.isExpanded = row.opens && toggled.contains(id)
      add { built.elements.append(TranscriptElement(id: id, kind: .tool(row))) }

      let detail = row.isExpanded ? toolDetail(id: id, name: name, input: input, call: call) : []

      if !detail.isEmpty { built.elements.append(TranscriptElement(id: "\(id)/detail", kind: .detail(detail), spacing: 8)) }
    }

    func flush() {
      flushImages()
      guard !commands.isEmpty else { return }

      let run = commands
      commands = []
      add {
        if run.count > 1 { return group(run, live: nil, into: &built, context: context) }

        single(run[0], into: &built, context: context)
      }
    }

    func attachments(_ blocks: [ContentBlock], id: String, paths: [String]) {
      let images = thumbnails(blocks, id: id)
      let files = paths.map { FilePaths.resolve($0, in: folder) }
      guard !images.isEmpty || !files.isEmpty else { return }

      flush()
      add { built.elements.append(TranscriptElement(id: "\(id)/attachments", kind: .attachments(images: images, files: files))) }
    }

    if let run = ShellRun(prompt: turn.prompt?.text) {
      add { built.elements.append(TranscriptElement(id: "\(turn.id)/shell", kind: .shell(command: run.command, output: run.output))) }
    } else if let prompt = turn.prompt, turn.handback == nil, turn.origin != "task_notification" {
      attachments(prompt, id: "\(turn.id)/prompt", paths: attachedPaths(of: turn, context: context))
    }

    for (index, item) in turn.items.enumerated() {
      switch item.content {
      case .text(let text):
        if !text.allSatisfy(\.isWhitespace) { flushImages() }

        for url in ViewerItems.linkedFiles(in: text, folder: folder) {
          let path = url.standardizedFileURL.path
          guard context.firstLinks[path] == turn.id, !context.touched.contains(path), !linked.contains(path), fileExists(url) else { continue }

          linked.insert(path)
          built.linked.append(path)
          flush()
          let row = ToolRow(id: "\(turn.id)/linked:\(path)", verb: linkedVerb, target: url.lastPathComponent, opens: false, tooltip: path, copy: CopySource(title: "Copy Path", text: path), file: path)
          add { built.elements.append(TranscriptElement(id: row.id, kind: .tool(row))) }
        }
      case .prompt(let blocks, let origin, let handback):
        guard handback == nil, origin != "task_notification" else { break }

        attachments(blocks, id: "\(turn.id)/\(index)", paths: context.attachedPaths[String(item.id.prefix { $0 != "#" })] ?? [])
      case .toolCall(let id):
        guard let call = context.transcript.toolCall(id) else { break }
        guard call.result != nil else {
          built.openCallIds.append(id)
          break
        }
        guard call.status == .completed else { break }

        let entry = Entry.tool(id: id, name: call.name, input: call.input, call: call)

        if call.name == "Bash" || call.name == terminalRun {
          flushImages()
          commands.append(entry)
          continue
        }

        if let patch = patchLines(call.output), !patch.isEmpty {
          flush()
          let path = toolPath(call.name, input: call.input).map { FilePaths.resolve($0, in: folder).standardizedFileURL }
          let continues = path != nil && lastEdit?.path == path && lastEdit?.count == built.elements.count
          let header = continues ? lastEdit?.header : nil
          add { edit(call, path: path, continues: continues, into: &built, context: context) }

          if let header { built.elements[header].kind = summed(built.elements[header].kind, with: built.elements[built.elements.count - 1].kind) }

          lastEdit = path.map { ($0, built.elements.count, header ?? built.elements.count - 1) }
        } else if call.name == ViewerItems.sendFileToolName {
          flush()
          add { single(.sentFile(id: id, call: call), into: &built, context: context) }
        } else if call.name == previewToolName, let page = PageCard(id: id, call: call) {
          flush()
          add { built.elements.append(TranscriptElement(id: "\(id)/page", kind: .page(page))) }
        } else if call.name == ViewerItems.showFileToolName {
          flush()
          add { single(entry, into: &built, context: context) }
        } else if !thumbnails(call.result ?? [], id: id).isEmpty {
          if !commands.isEmpty { flush() }

          images.append(entry)
          continue
        }

        flushImages()
      default:
        break
      }
    }

    flush()
    guard !built.elements.isEmpty else { return built }

    built.elements.insert(TranscriptElement(id: "\(turn.id)/heading", kind: .heading(heading(of: turn, context: context), date: turn.startedAt), spacing: 30), at: 0)

    for index in built.elements.indices { built.elements[index].turn = turn.id }

    return built
  }

  /// An edit's diff under the file's name, which links the file at its first changed line while it exists and gives the lines added and
  /// removed. An edit that `continues` the one just before it, to the same file, leaves the name out.
  private func edit(_ call: ToolCall, path: URL?, continues: Bool, into built: inout BuiltTurn, context: Context) {
    let row = row(id: call.id, name: call.name, input: call.input, call: call, context: context)
    let line = call.output?["structuredPatch"]?.array?.first?["newStart"]?.int ?? 1
    let link = path.flatMap { fileExists($0) ? URL(filePath: $0.path + ":\(line)") : nil }
    let detail = toolDetail(id: call.id, name: call.name, input: call.input, call: call).map { block -> DetailBlock in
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
    if let run = ShellRun(prompt: turn.prompt?.text) { return run.command ?? oneLine(run.output, limit: 120) }

    guard let prompt = turn.prompt?.text else { return "" }

    switch promptKind(prompt, images: [], paths: attachedPaths(of: turn, context: context), origin: turn.origin, id: "", folder: context.folder) {
    case .prompt(let text, _, _, _, _)?:
      return text.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    case .notice(_, let text, _, _)?:
      return text
    default:
      let row = messages(id: "", text: prompt, handback: turn.handback, context: context).first?.row
      return row.map { [$0.verb, $0.target].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
    }
  }
}
