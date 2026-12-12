import ClaudeEngine

func isVisibleTranscriptMessage(_ raw: JSONValue) -> Bool {
  let kind = raw["type"]?.string
  let queued = raw["attachment"]

  if kind == "attachment" { return queued?["type"]?.string == "queued_command" && queued?["humanTurn"]?.bool == true }

  guard kind == "user" || kind == "assistant", raw["parent_tool_use_id"]?.string == nil, raw["isSidechain"]?.bool != true,
    raw["isMeta"]?.bool != true, raw["isCompactSummary"]?.bool != true, raw["turnOrigin"]?.string != "task_notification",
    raw["origin"]?["kind"]?.string != "task-notification",
    let content = raw["message"]?["content"] else { return false }

  if let text = content.string { return !text.allSatisfy(\.isWhitespace) }

  return content.array?.contains { block in
    switch block["type"]?.string {
    case "text": block["text"]?.string?.allSatisfy(\.isWhitespace) == false
    case "image", "document": true
    default: false
    }
  } ?? false
}
