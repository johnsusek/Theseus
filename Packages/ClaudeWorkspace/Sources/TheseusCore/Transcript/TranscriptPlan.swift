import ClaudeEngine
import ClaudeWorkspace
import Foundation

let planToolName = "mcp__ccd_turn__update_plan"

struct TranscriptPlan {
  var steps: [(title: String, status: TaskItem.Status, session: String?)] = []
  /// The step that was in progress when each Agent call was made, by the call's id.
  var agentSteps: [String: Int] = [:]
  /// Whether each session this one started is still working, by its short name.
  var sessions: [String: Bool] = [:]
}

/// The desktop app's task list as the session's `update_plan` calls left it, and the state of the sessions its steps were handed to.
func transcriptPlan(_ transcript: Transcript) -> TranscriptPlan {
  var plan = TranscriptPlan()
  var names: [String: String] = [:]

  // The app's notes say when a session it started ends a turn, and list each one's state.
  func read(_ note: String) {
    for finished in EnglishMarkers.finishedSessions(note) {
      if let name = names[finished.id] { plan.sessions[name] = false }
    }

    for linked in EnglishMarkers.linkedSessions(note) {
      names[linked.id] = linked.name
      plan.sessions[linked.name] = ["working", "needs the user"].contains(linked.state)
    }
  }

  for turn in transcript.turns {
    if let prompt = turn.prompt?.text { read(prompt) }

    for item in turn.items {
      if case .prompt(let blocks, _, _) = item.content { read(blocks.text) }

      guard case .toolCall(let id) = item.content, let call = transcript.toolCall(id) else { continue }

      if call.name == "mcp__ccd_session__start_session", let name = call.input["name"]?.string, let started = call.result.flatMap({ EnglishMarkers.startedSessionId($0.text) }) {
        names[started] = name
        plan.sessions[name] = true
      }

      if call.name == "SendMessage", let name = call.input["to"]?.string.flatMap({ names[$0] }) { plan.sessions[name] = true }

      if call.name == "Agent" || call.name == "Task" { plan.agentSteps[id] = plan.steps.firstIndex { $0.status == .inProgress } }

      guard call.name == planToolName, !call.isError else { continue }

      let input = call.input

      // A new list starts over, so agents started under the old one belong to none of its steps.
      if let items = input["items"]?.array {
        plan.steps = items.map { (title: $0["content"]?.string ?? "", status: $0["status"]?.string.flatMap(TaskItem.Status.init) ?? .pending, session: $0["session"]?.string) }
        plan.agentSteps = [:]
      }

      if input["advance"]?.bool == true {
        if let current = plan.steps.firstIndex(where: { $0.status == .inProgress }) { plan.steps[current].status = .completed }

        if let next = plan.steps.firstIndex(where: { $0.status == .pending }) { plan.steps[next].status = .inProgress }
      }

      for number in (input["done"]?.array ?? []).compactMap(\.int) where plan.steps.indices.contains(number - 1) { plan.steps[number - 1].status = .completed }

      if let number = input["start"]?.int, plan.steps.indices.contains(number - 1) { plan.steps[number - 1].status = .inProgress }
    }
  }

  return plan
}

/// The card the last turn ends with: the plan while the turn runs and a step is left, or, once a turn that changed the plan ends,
/// the plan while agents its current step started still run. Without a plan, the CLI's task list while the turn runs.
func cardSteps(_ plan: TranscriptPlan, tasks: [TaskItem], isRunning: Bool, hasPlanned: Bool, agents: [String: ClaudeTask]) -> [PlanStep] {
  let state: (TaskItem.Status) -> PlanStep.State = { $0 == .completed ? .done : $0 == .inProgress ? .running : .pending }

  guard !plan.steps.isEmpty else { return isRunning ? tasks.map { PlanStep(title: $0.status == .inProgress ? $0.activeForm ?? $0.subject : $0.subject, state: state($0.status)) } : [] }

  var steps = plan.steps.map { step in PlanStep(title: step.title, state: state(step.status), session: step.session.map { ($0, plan.sessions[$0] ?? false) }) }
  let handedOff = steps.contains { $0.session?.isWorking == true }

  if isRunning { return steps.contains { $0.state != .done } || handedOff ? steps : [] }

  guard hasPlanned else { return [] }

  // Steps handed to sessions that still work wait on them, as a step waits on its agents.
  for index in steps.indices where steps[index].session?.isWorking == true && steps[index].state != .done { steps[index].state = .waiting }

  guard let current = plan.steps.firstIndex(where: { $0.status == .inProgress }) else { return handedOff ? steps : [] }

  let working = plan.agentSteps.count { $0.value == current && agents[$0.key]?.status.isActive == true }
  guard working > 0 || handedOff else { return [] }

  if working > 0 {
    steps[current].state = .waiting
    steps[current].note = subagentsWorking(working)
  }

  return steps
}

func subagentsWorking(_ count: Int) -> String { count == 1 ? "1 subagent working" : "\(count) subagents working" }
