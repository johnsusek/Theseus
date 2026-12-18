import ClaudeEngine
import Foundation

extension Transcript {
  struct AgentFrames {
    let root: ClaudeTask
    let nested: [ClaudeTask]
  }

  func agentFrames(_ toolUseId: String) -> AgentFrames? {
    guard let root = task(toolUseId) else { return nil }

    var queue = tasks.filter { $0.parentId == toolUseId }
    var seen: Set = [toolUseId]
    var nested: [ClaudeTask] = []

    while !queue.isEmpty {
      let child = queue.removeFirst()
      guard seen.insert(child.id).inserted else { continue }

      nested.append(child)
      queue += tasks.filter { $0.parentId == child.id }
    }

    return AgentFrames(root: root, nested: nested)
  }

  /// The agent the Agent call `toolUseId` started, as a conversation of its own: the call's prompt opens its one turn, the agent's
  /// messages run on its main thread, and the agents it started keep theirs. The turn ends once the agent stops being active.
  /// Nil when no such agent is in this transcript.
  public func agentTranscript(_ toolUseId: String) -> Transcript? {
    agentFrames(toolUseId).map(agentTranscript)
  }

  func agentTranscript(_ frames: AgentFrames) -> Transcript {
    let task = frames.root
    var transcript = Transcript()
    let prompt = task.prompt ?? ""
    let date = task.startedAt.map { JSONValue.string($0.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) } ?? .null
    let opening: JSONValue = ["type": "user", "message": ["role": "user", "content": .string(prompt)], "uuid": .string(task.id), "timestamp": date, "parent_tool_use_id": .null, "isReplay": true]

    do {
      transcript.apply(try Message.decode(opening, from: opening.encoded()))
    } catch {
      log.error("Agent \(task.id, privacy: .public) opening not decoded: \(error.localizedDescription, privacy: .public)")
    }

    for message in task.messages {
      // The agent's own copy of its prompt, which the opening already shows.
      if case .user(let user) = message.kind, user.content.text == prompt, !user.content.contains(where: { if case .toolResult = $0 { true } else { false } }) { continue }

      var fields = message.raw.object ?? [:]
      fields["parent_tool_use_id"] = .null
      transcript.apply(Message(kind: message.kind, raw: .object(fields)))
    }

    // Each nested agent's messages follow the call that started it, as the main transcript applies them.
    for nested in frames.nested {
      for message in nested.messages { transcript.apply(message) }
    }

    // Task frames reach only the main transcript, which therefore knows each agent's state best.
    transcript.tasks = transcript.tasks.map { self.task($0.id) ?? $0 }

    if !task.status.isActive { transcript.endTurn() }

    return transcript
  }
}
