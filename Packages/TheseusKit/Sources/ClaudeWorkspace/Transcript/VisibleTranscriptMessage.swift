import ClaudeEngine

func isVisibleTranscriptMessage(_ raw: JSONValue) -> Bool {
  let kind = raw["type"]?.string
  let queued = raw["attachment"]

  if kind == "attachment" { return queued?["type"]?.string == "queued_command" && queued.map(isQueuedHumanPrompt) == true }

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

/// A prompt the user sent mid-turn. The CLI sets `humanTurn` only on some of them, and none from 2.1.327 carry an origin,
/// so the human is whoever sent a prompt-mode command that no peer, coordinator or task claims.
func isQueuedHumanPrompt(_ queued: JSONValue) -> Bool {
  queued["commandMode"]?.string == "prompt" && (queued["origin"]?["kind"]?.string ?? "human") == "human"
}
