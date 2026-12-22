import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusCore

/// Builds a transcript from stream-json frames, as a live session would.
package func transcript(_ frames: [JSONValue]) throws -> Transcript {
  var transcript = Transcript()
  for frame in frames { transcript.apply(try frame.decode(Message.self)) }
  return transcript
}

package func prompt(_ text: String, at time: String = "10:00:00", origin: String? = nil) -> JSONValue {
  var frame: [String: JSONValue] = ["type": "user", "isReplay": true, "uuid": .string("u-" + time), "timestamp": .string("2026-11-20T\(time).000Z"), "message": ["content": .string(text)], "parent_tool_use_id": nil]
  frame["turnOrigin"] = origin.map(JSONValue.string)
  return .object(frame)
}

/// A subagent's hand-back of `report`, with the framing the CLI puts around it in the prompt's text.
package func handBack(_ agent: String, _ report: String, at time: String = "10:01:00") -> JSONValue {
  let text = "Another Claude session sent a message:\n<agent-message from=\"\(agent)\">\n[Subagent hand-back] The report follows:\n  \(report)\n</agent-message>"
  return ["type": "user", "isReplay": true, "uuid": .string("h-" + time), "timestamp": .string("2026-11-20T\(time).000Z"), "message": ["content": .string(text)], "parent_tool_use_id": nil, "turnOrigin": "peer",
          "origin": ["kind": "peer", "from": .string(agent), "senderTaskId": .string(agent), "handback": true, "handbackReportText": .string(report)]]
}

package func said(_ text: String, uuid: String = UUID().uuidString) -> JSONValue {
  ["type": "assistant", "uuid": .string(uuid), "message": ["id": "m", "model": "x", "content": [["type": "text", "text": .string(text)]]], "parent_tool_use_id": nil]
}

package func thought(_ text: String) -> JSONValue {
  ["type": "assistant", "uuid": .string(UUID().uuidString), "message": ["id": "m", "model": "x", "content": [["type": "thinking", "thinking": .string(text), "signature": "s"]]], "parent_tool_use_id": nil]
}

package func call(_ id: String, _ name: String, _ input: JSONValue = [:], at time: String = "10:00:01") -> JSONValue {
  ["type": "assistant", "uuid": .string("a-" + id), "timestamp": .string("2026-11-20T\(time).000Z"), "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]]], "parent_tool_use_id": nil]
}

/// `nonExecution` is the CLI's `non_execution_kind` for a call that did not run to its end, such as `user-rejected`.
package func returned(_ id: String, _ text: String, output: JSONValue = [:], isError: Bool = false, nonExecution: String? = nil, at time: String = "10:00:02") -> JSONValue {
  var frame: [String: JSONValue] = ["type": "user", "uuid": .string("r-" + id), "timestamp": .string("2026-11-20T\(time).000Z"), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(isError)]]], "parent_tool_use_id": nil, "tool_use_result": output]
  frame["tool_result_meta"] = nonExecution.map { [["id": .string(id), "non_execution_kind": .string($0)]] }
  return .object(frame)
}

package func finished(milliseconds: Int = 112_000) -> JSONValue {
  ["type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "duration_ms": .number(Double(milliseconds)), "duration_api_ms": 4]
}

/// A builder whose dates and numbers read the same on every machine.
package func makeBuilder() -> TranscriptBuilder {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
  return TranscriptBuilder(calendar: calendar, locale: Locale(identifier: "en_US"))
}

extension TranscriptElement {
  /// A short name for the element's kind, for comparing a transcript's shape.
  package var shape: String {
    switch kind {
    case .prompt(let text, let images, let files, _, _): "prompt(\(([text] + (images.isEmpty ? [] : ["+\(images.count) images"]) + files.map { "+" + $0.lastPathComponent }).joined(separator: " ")))"
    case .notice(let symbol, let text, _, let link, let action, let isWarning): "\(isWarning ? "warning" : "notice")(\(symbol), \(text)\(link.map { ", \($0)" } ?? "")\(action.map { ", \($0)" } ?? ""))"
    case .reply(let text): "reply(\(text))"
    case .thought(let text): "thought(\(text))"
    case .activity(let text, _): "activity(\(text))"
    case .tool(let row): "tool(\([row.verb, row.target].filter { !$0.isEmpty }.joined(separator: " ")))"
    case .group(let group): group.activity.map { "live(\($0.text))" } ?? "group(\(group.summary))"
    case .shell(let command, let output): "shell(\(command.map { $0 + " | " } ?? "")\(output))"
    case .question(let questions): "question(\(questions.map { "\($0.question) = \($0.answer ?? "")" }.joined(separator: ", ")))"
    case .widget(let widget): "widget(\(widget.title))"
    case .image(let image): "image(\(URL(filePath: image.path).lastPathComponent))"
    case .file(let file): "file(\(URL(filePath: file.path).lastPathComponent))"
    case .page(let page): "page(\(page.place))"
    case .review(let card): "review(\(card.heading): \(card.findings.map { [$0.severity, $0.outcome, $0.title].compactMap { $0 }.joined(separator: " ") }.joined(separator: ", ")))"
    case .ask(let text, _): "ask(\(text))"
    case .detail: "detail"
    case .tasks(let steps): "tasks(\(steps.map { "\($0.state) \($0.title)\($0.note.map { " (\($0))" } ?? "")\($0.session.map { " [\($0.name) \($0.isWorking ? "working" : "done")]" } ?? "")" }.joined(separator: ", ")))"
    case .status(let text): "status(\(text))"
    case .permission(let requestId): "permission(\(requestId))"
    case .nextStep(let step): "next(\(step.recap) | \(step.ask ?? "") \(step.actions))"
    // The date's wording follows the year the test runs in, so only the duration is compared here.
    case .sendNow: "sendNow"
    case .heading(let text, _): "heading(\(text))"
    case .attachments(let images, let files): "attachments(\(([images.isEmpty ? "" : "+\(images.count) images"] + files.map { "+" + $0.lastPathComponent }).filter { !$0.isEmpty }.joined(separator: " ")))"
    case .gallery(let images): "gallery(\(images.count))"
    case .footer(let footer): "footer(\(footer.text.components(separatedBy: " \u{B7} ").last ?? ""))"
    case .versions(let versions): "versions(\(versions.index + 1) of \(versions.ids.count))"
    }
  }
}
