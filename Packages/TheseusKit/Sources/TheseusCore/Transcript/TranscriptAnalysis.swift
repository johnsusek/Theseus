import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension TranscriptBuilder {
  struct TurnLayout: Equatable {
    var isRunning = false
    var isLatest = false
    var tasks: [PlanStep] = []
    var activity: Activity?
    /// Commands run from code blocks in this turn, shown under their blocks.
    var runs: [ShellRun] = []
    /// The turn opens with a command shown under an earlier turn's code block.
    var isAttached = false
    /// The next turn answered this turn's next-step question by running a command.
    var isFollowedByRun = false
    /// The next turn reads as more of this one, so this one leaves the footer to it.
    var continuesInNext = false
    var switchedMode: PermissionMode?
  }

  struct Context {
    let transcript: Transcript
    let pending: [PendingRequest]
    let agents: [String: ClaudeTask]
    let folder: URL?
    let attachedPaths: [String: [String]]
    let isLive: Bool
    let outcomes: [String: String]
    let handedBack: Set<String>
    /// In Activity, the turn that first links each file, by its standardized path.
    var firstLinks: [String: Int] = [:]
    /// In Activity, the files the conversation edited, showed or sent, which it lists as those and not as links.
    var touched: Set<String> = []
    var layout = TurnLayout()
  }

  struct Analysis {
    let context: Context
    let working: Int
    let isQueuedBehind: Bool
    private let isLastRunning: Bool
    private let hasSent: Bool
    private let activity: Activity?
    private let tasks: [PlanStep]
    private let runs: [Int: [ShellRun]]
    private let attached: Set<Int>

    init(_ input: TranscriptInput, scope: TranscriptScope) {
      let transcript = input.transcript
      let turns = transcript.turns
      let agents = Dictionary(transcript.tasks.map { ($0.id, $0) }) { first, _ in first }
      var handedBack: Set<String> = []
      var outcomes: [String: String] = [:]
      var runs: [Int: [ShellRun]] = [:]
      var attached: Set<Int> = []
      var replied: Turn?

      // A later report's outcomes also mark the findings in the original review card.
      for call in transcript.toolCalls where call.name == "ReportFindings" {
        for finding in call.input["findings"]?.array ?? [] {
          if let outcome = finding["outcome"]?.string { outcomes[findingKey(finding)] = outcome }
        }
      }

      for turn in turns {
        if let handback = turn.handback { handedBack.insert(handback.agentId) }

        for item in turn.items {
          if case .prompt(_, _, let handback?) = item.content { handedBack.insert(handback.agentId) }
        }

        guard let run = ShellRun(prompt: turn.prompt?.text) else {
          replied = turn
          continue
        }

        // A command sits under the code block that ran it. Its own reply can carry the next command.
        defer { if !turn.items.isEmpty { replied = turn } }

        guard let previous = replied, previous.items.contains(where: { item in
          guard case .text(let text) = item.content else { return false }

          return fencedBlocks(text).contains { $0.code == run.command }
        }) else { continue }

        runs[previous.id, default: []].append(run)
        attached.insert(turn.id)
      }

      let plan = transcriptPlan(transcript)
      let isLastRunning = input.isLive && turns.last?.status == .running
      let lastPlans = turns.last?.toolCallIds.contains { transcript.toolCall($0)?.name == planToolName } == true
      let tasks = cardSteps(plan, tasks: input.tasks, isRunning: isLastRunning, hasPlanned: lastPlans, agents: agents)
      let shownInCard = tasks.contains { $0.state == .waiting }
      let currentStep = plan.steps.firstIndex { $0.status == .inProgress }

      var context = Context(transcript: transcript, pending: input.pending, agents: agents, folder: input.folder, attachedPaths: input.attachedPaths, isLive: input.isLive, outcomes: outcomes, handedBack: handedBack)

      if scope == .activity { (context.firstLinks, context.touched) = Self.files(of: transcript, folder: input.folder) }

      self.context = context
      self.isLastRunning = isLastRunning
      self.tasks = tasks
      self.runs = runs
      self.attached = attached
      hasSent = !input.sent.isEmpty
      activity = input.activity
      isQueuedBehind = isLastRunning && turns.last?.prompt != nil
      // Agents still working after their turn, apart from those counted in the task list card.
      working = isLastRunning || !input.isLive ? 0 : agents.values.count { task in
        task.kind == .agent && task.parentId == nil && task.status.isActive && !(shownInCard && currentStep != nil && plan.agentSteps[task.id] == currentStep)
      }
    }

    /// The turn that first links each file in a reply, and the files the conversation's own finished calls edited, showed or sent.
    private static func files(of transcript: Transcript, folder: URL?) -> (firstLinks: [String: Int], touched: Set<String>) {
      let base = folder ?? URL(filePath: "/")
      var firstLinks: [String: Int] = [:]
      var touched: Set<String> = []

      for turn in transcript.turns {
        for item in turn.items {
          switch item.content {
          case .text(let text):
            for url in ViewerItems.linkedFiles(in: text, folder: base) where firstLinks[url.standardizedFileURL.path] == nil { firstLinks[url.standardizedFileURL.path] = turn.id }
          case .toolCall(let id):
            guard let call = transcript.toolCall(id), call.status == .completed else { break }

            var paths: [String] = []

            if call.name == ViewerItems.sendFileToolName {
              paths = (call.input["files"]?.array ?? []).compactMap(\.string)
            } else if call.name == ViewerItems.showFileToolName, let path = call.input["path"]?.string {
              paths = [path]
            } else if patchLines(call.output)?.isEmpty == false, let path = toolPath(call.name, input: call.input) {
              paths = [path]
            }

            for path in paths { touched.insert(FilePaths.resolve(path, in: base).path) }
          default:
            break
          }
        }
      }

      return (firstLinks, touched)
    }

    func layout(for turn: Turn, next: Turn?, previousMode: PermissionMode?) -> TurnLayout {
      let isLast = next == nil
      let isRunning = isLast && isLastRunning
      let isFollowedByRun = next.map { attached.contains($0.id) } ?? false
      let continuesInNext = isFollowedByRun || next?.origin == "task_notification" || next?.origin == "host_synthetic" || next?.handback != nil
      let switchedMode = previousMode != nil && previousMode != turn.permissionMode ? turn.permissionMode : nil

      // A wrap-up card can appear while the latest turn is still running.
      return TurnLayout(isRunning: isRunning, isLatest: isLast && !hasSent, tasks: isLast ? tasks : [], activity: isRunning ? activity : nil, runs: runs[turn.id] ?? [], isAttached: attached.contains(turn.id), isFollowedByRun: isFollowedByRun, continuesInNext: continuesInNext, switchedMode: switchedMode)
    }
  }
}

/// Matches a finding in a later report to the same finding in an earlier one.
func findingKey(_ finding: JSONValue) -> String {
  "\(finding["file"]?.string ?? "")|\(finding["short_summary"]?.string ?? finding["summary"]?.string ?? "")"
}
