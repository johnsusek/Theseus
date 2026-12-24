import ClaudeEngine
import ClaudeWorkspace
import Foundation

private let mostLines = 2000

extension TranscriptElement {
  /// How many lines of a command's or a tool's output show before the rest folds away.
  public static let foldedOutputLines = 16
}

/// A unified diff's hunk header, "@@ -3,2 +3,3 @@": the lines its hunk starts at in the old file and the new.
public struct HunkHeader {
  /// The first line of the hunk in the old file.
  public let oldStart: Int
  /// The first line of the hunk in the new file.
  public let newStart: Int

  /// Nil for a line that is not a hunk header.
  public init?(_ line: String) {
    guard let match = line.prefixMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)/) else { return nil }

    oldStart = Int(match.1) ?? 1
    newStart = Int(match.2) ?? 1
  }
}

extension TurnBuilding {
  /// What an expanded row shows: Bash's command and output, an edit's patch, anything else's result text.
  func toolDetail(id: String, name: String, input: JSONValue, kind: ToolKind, call: ToolCall?) -> [DetailBlock] {
    // A streaming call's input still grows, so only a call with its frame is kept.
    guard let call else { return buildDetail(id: id, name: name, input: input, kind: kind, call: nil) }

    let key = CallCache.DetailKey(call: CallCache.CallState(call), isUnfolded: unfolded.contains(id))
    return calls.details.value(id, key: key) { buildDetail(id: id, name: name, input: input, kind: kind, call: call) }
  }

  private func buildDetail(id: String, name: String, input: JSONValue, kind: ToolKind, call: ToolCall?) -> [DetailBlock] {
    var blocks: [DetailBlock] = []
    // The CLI's display leaves out the sandbox's report of denied access, which is for Claude.
    var result = call?.result.map { $0.text.replacing(/<sandbox_violations>[\s\S]*?<\/sandbox_violations>/, with: "").trimmingCharacters(in: .newlines).unwrappingOutput } ?? ""

    // A polled task's result tags its fields; only its output is for the user.
    if kind == .taskOutput, result.hasPrefix("<retrieval_status>") { result = result.firstMatch(of: /<output>\n?([\s\S]*?)\n?<\/output>/).map { String($0.1) } ?? "" }

    if [.shell, .terminal].contains(kind), let command = input["command"]?.string {
      let shown = bounded("$ " + command)
      blocks.append(.command(shown.text))
      blocks += shown.trailer
    } else if toolPhrase(for: name).showsRawInput {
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

    var patch = call.isError ? [] : patchLines(call.output) ?? []

    if let diffContext { patch = trimmed(patch, context: diffContext) }

    if !patch.isEmpty {
      let shown = capped(patch, id: id)
      blocks.append(.diff(shown.lines, file: toolPath(kind, input: input).map { URL(filePath: $0).lastPathComponent }))
      blocks += shown.trailer
    } else if !result.isEmpty {
      let shown = capped(result.components(separatedBy: "\n"), id: id)
      blocks.append(.output(shown.lines.joined(separator: "\n"), language: codeLanguage(ofOutput: result)))
      blocks += shown.trailer
    }

    return blocks
  }

  /// `patch` with only the unchanged lines within `context` of a change in the same hunk. Each run of kept lines gets its own hunk header,
  /// so the diff shows a gap where lines were left out.
  private func trimmed(_ patch: [String], context: Int) -> [String] {
    var lines: [(text: String, hunk: Int, old: Int, new: Int)] = []
    var hunk = 0
    var old = 1
    var new = 1

    for line in patch {
      if let header = HunkHeader(line) {
        hunk += 1
        old = header.oldStart
        new = header.newStart
        continue
      }

      lines.append((line, hunk, old, new))

      if !line.hasPrefix("+") && !line.hasPrefix("\\") { old += 1 }

      if !line.hasPrefix("-") && !line.hasPrefix("\\") { new += 1 }
    }

    let changes = lines.indices.filter { lines[$0].text.hasPrefix("+") || lines[$0].text.hasPrefix("-") }
    // A new file's lines are all changes and have no header to number them from.
    guard hunk > 0, !changes.isEmpty else { return patch }

    var keep = Set<Int>()

    for index in changes {
      for near in max(0, index - context)...min(lines.count - 1, index + context) where lines[near].hunk == lines[index].hunk { keep.insert(near) }
    }

    var runs: [[Int]] = []

    for index in keep.sorted() {
      if let last = runs.last?.last, last == index - 1, lines[last].hunk == lines[index].hunk { runs[runs.count - 1].append(index) } else { runs.append([index]) }
    }

    return runs.flatMap { run in
      let body = run.map { lines[$0].text }
      let oldCount = body.filter { !$0.hasPrefix("+") && !$0.hasPrefix("\\") }.count
      let newCount = body.filter { !$0.hasPrefix("-") && !$0.hasPrefix("\\") }.count
      return ["@@ -\(lines[run[0]].old),\(oldCount) +\(lines[run[0]].new),\(newCount) @@"] + body
    }
  }

  /// A tool's input in full, up to the most lines and line length an unfolded output shows, so a huge heredoc or argument cannot stall the render.
  private func bounded(_ text: String) -> (text: String, trailer: [DetailBlock]) {
    let lines = text.components(separatedBy: "\n")
    let shown = lines.prefix(mostLines).map { $0.count > 2000 ? String($0.prefix(2000)) + "\u{2026}" : $0 }
    let trailer: [DetailBlock] = lines.count > mostLines ? [.note(String(localized: .transcriptMoreLinesNotShown(count: (lines.count - mostLines).formatted(.number.locale(locale)))))] : []
    return (shown.joined(separator: "\n"), trailer)
  }

  /// The lines to show of a long output, and the lines under them that say what was left out.
  private func capped(_ lines: [String], id: String) -> (lines: [String], trailer: [DetailBlock]) {
    let isUnfolded = unfolded.contains(id)
    let limit = isUnfolded ? mostLines : TranscriptElement.foldedOutputLines
    let shown = lines.prefix(limit).map { $0.count > 2000 ? String($0.prefix(2000)) + "\u{2026}" : $0 }
    var trailer: [DetailBlock] = []

    if lines.count > limit, !isUnfolded { trailer.append(.more(id: "\(id)/more", hidden: lines.count - limit)) }

    if lines.count > limit, isUnfolded { trailer.append(.note(String(localized: .transcriptMoreLinesNotShown(count: (lines.count - limit).formatted(.number.locale(locale)))))) }

    if lines.count > TranscriptElement.foldedOutputLines, isUnfolded { trailer.append(.less(id: "\(id)/more")) }

    return (shown, trailer)
  }
}
