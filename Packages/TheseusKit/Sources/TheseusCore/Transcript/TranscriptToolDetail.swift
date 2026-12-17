import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension TranscriptBuilder {
  private static let cappedLines = 16
  private static let mostLines = 2000

  /// What an expanded row shows: Bash's command and output, an edit's patch, anything else's result text.
  func toolDetail(id: String, name: String, input: JSONValue, call: ToolCall?) -> [DetailBlock] {
    // A streaming call's input still grows, so only a call with its frame is kept.
    guard let call else { return buildDetail(id: id, name: name, input: input, call: nil) }

    let key = CallCache.DetailKey(call: CallCache.CallState(call), isUnfolded: unfolded.contains(id))

    if let kept = calls.details[id], kept.key == key { return kept.detail }

    let detail = buildDetail(id: id, name: name, input: input, call: call)
    calls.details[id] = (key, detail)
    return detail
  }

  private func buildDetail(id: String, name: String, input: JSONValue, call: ToolCall?) -> [DetailBlock] {
    var blocks: [DetailBlock] = []
    // The CLI's display leaves out the sandbox's report of denied access, which is for Claude.
    var result = call?.result.map { $0.text.replacing(/<sandbox_violations>[\s\S]*?<\/sandbox_violations>/, with: "").trimmingCharacters(in: .newlines).unwrappingOutput } ?? ""

    // A polled task's result tags its fields; only its output is for the user.
    if name == "TaskOutput", result.hasPrefix("<retrieval_status>") { result = result.firstMatch(of: /<output>\n?([\s\S]*?)\n?<\/output>/).map { String($0.1) } ?? "" }

    if name == "Bash" || name == terminalRun, let command = input["command"]?.string {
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
}
