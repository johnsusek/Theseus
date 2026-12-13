import ClaudeEngine
import ClaudeWorkspace
import Testing

struct SessionSettingsTests {
  @Test func restoresTheLastMainReplyAndKeepsUnreportedPicks() throws {
    var transcript = Transcript()
    let frames: [JSONValue] = [
      ["type": "user", "isReplay": true, "permissionMode": "plan", "message": ["content": "Go"], "parent_tool_use_id": nil],
      ["type": "assistant", "requestedModel": "opus", "message": ["id": "message-1", "model": "claude-opus-5-5", "content": [["type": "text", "text": "Working."]], "usage": ["speed": "fast"]], "parent_tool_use_id": nil],
      ["type": "assistant", "message": ["id": "message-2", "model": "claude-haiku-5-5", "content": [["type": "text", "text": "Agent."]]], "parent_tool_use_id": "tool"],
      ["type": "assistant", "message": ["id": "message-3", "model": "<synthetic>", "content": [["type": "text", "text": "Notice."]]], "parent_tool_use_id": nil]
    ]

    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }

    let fallback = SessionSettings(model: "sonnet", effort: "medium", permissionMode: .default, fastMode: false)
    #expect(SessionSettings(transcript: transcript, fallback: fallback, models: []) == SessionSettings(model: "opus", effort: "medium", permissionMode: .plan, fastMode: true))
    #expect(SessionSettings(transcript: Transcript(), fallback: fallback, models: []) == fallback)
  }
}
