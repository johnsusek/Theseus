import AppKit
import ClaudeEngine

/// What the agents badge in the prompt shows, as plain values.
struct ChipCounts: Equatable {
  var runningAgents = 0
  /// The badge also stays while its popover is open, where it can read zero.
  var showsAgents = false

  var agentsTooltip: String { runningAgents == 1 ? String(localized: .statusAgentsOne) : String(localized: .statusAgentsMany(count: runningAgents)) }
}

/// One line of a meter popover: a title, a detail and a value on one line, and a bar under them when there is a fraction.
struct MeterRow: Equatable {
  /// How close a limit is, which colors its bar and the toolbar ring.
  enum Level: Comparable {
    case normal, warning, critical

    init(severity: String) { self = severity == "critical" ? .critical : severity == "warning" ? .warning : .normal }

    var color: NSColor {
      switch self {
      case .normal: .controlAccentColor
      case .warning: .systemOrange
      case .critical: .systemRed
      }
    }
  }

  var title: String
  var value: String
  var fraction: Double?
  var detail: String?
  var level = Level.normal
}

/// How full the context is, shown in the prompt next to Send.
struct ContextMeter: Equatable {
  var used = 0
  var max = 0

  var fraction: Double { max > 0 ? min(Double(used) / Double(max), 1) : 0 }

  /// "Context: 54.8k of 200k tokens (27%)"
  func tooltip(locale: Locale = .current) -> String {
    String(localized: .statusContext(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded())))
  }

  /// The popover's rows: how full the context is, then what fills it.
  func rows(_ categories: [ContextUsage.Category], locale: Locale = .current) -> [MeterRow] {
    let total = MeterRow(title: String(localized: .contextTitle), value: String(localized: .contextValue(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded()))), fraction: fraction)
    return [total] + categories.filter { $0.tokens > 0 }.map { MeterRow(title: $0.name, value: shortCount($0.tokens, locale: locale)) }
  }
}

/// The plan limits as the toolbar's ring and its popover show them. A limit scoped to one model, such as Weekly Fable, shows only
/// while the conversation on screen runs that model. Empty when the account has no limits or none were read yet.
struct PlanMeter {
  let plan: String?
  let limits: [PlanUsage.Limit]

  /// `model` is the resolved id the session runs, such as `claude-fable-5-2`.
  init(_ usage: PlanUsage?, model: String?) {
    let all = usage?.rateLimitsAvailable == true ? usage?.limits ?? [] : []
    plan = usage?.subscriptionType?.capitalized
    limits = all.filter { limit in limit.scopeName.map { model?.lowercased().contains($0.lowercased()) == true } ?? true }
  }

  /// How full the fullest limit is.
  var fraction: Double { min((limits.map(\.percent).max() ?? 0) / 100, 1) }
  var level: MeterRow.Level { limits.map { MeterRow.Level(severity: $0.severity) }.max() ?? .normal }
  var header: String { plan.map { String(localized: .planUsageHeaderPlan(plan: $0)) } ?? String(localized: .planUsageHeader) }

  /// "5-hour limit 76%, Weekly all models 29%"
  var summary: String? {
    limits.isEmpty ? nil : limits.map { String(localized: .planUsageSummary(limit: Self.title($0), percent: Int($0.percent.rounded()))) }.formatted(.list(type: .and, width: .narrow))
  }

  func rows(now: Date = .now) -> [MeterRow] {
    limits.map { limit in
      let resets = limit.resetsAt.flatMap { try? Date($0, strategy: .iso8601) }
      let detail = resets.map { date in
        Calendar.current.isDate(date, inSameDayAs: now) ? String(localized: .planUsageResetsAt(time: date.formatted(date: .omitted, time: .shortened))) : String(localized: .planUsageResets(time: date.formatted(.dateTime.weekday(.abbreviated).hour().minute())))
      }
      return MeterRow(title: Self.title(limit), value: String(localized: .planUsagePercent(percent: Int(limit.percent.rounded()))), fraction: limit.percent / 100, detail: detail, level: MeterRow.Level(severity: limit.severity))
    }
  }

  private static func title(_ limit: PlanUsage.Limit) -> String {
    if limit.group == "session" { return String(localized: .planUsageFiveHour) }

    if let model = limit.scopeName { return String(localized: .planUsageWeeklyScoped(model: model)) }

    return limit.group == "weekly" ? String(localized: .planUsageWeeklyAll) : limit.kind
  }
}

/// One agent in the agents list.
struct AgentRow: Equatable, Identifiable {
  enum State: Equatable {
    case running, done, failed, stopped
  }

  let id: String
  /// What `stopTask` takes, once the CLI has given the agent one.
  let taskId: String?
  let title: String
  /// The agent's type and what it is doing: "Explore · Reading TerminalView.swift".
  let detail: String
  let state: State
  let startedAt: Date?
  /// How long a finished agent ran.
  let duration: Duration?
  let tokens: String
  /// The agent's glyph in `AgentIcons`.
  let icon: String
}

/// The glyph of the agent started by the call `id`: the session's agents take the 12 glyphs in the order they started, so agents running
/// together look different.
func agentIcon(_ id: String, in transcript: Transcript) -> String {
  "agent-\((transcript.tasks.filter { $0.kind == .agent }.firstIndex { $0.id == id } ?? 0) % 12)"
}

/// One changed file in the changes list.
struct ChangeRow: Equatable, Identifiable {
  let path: String
  let name: String
  /// The file's folder below the session's working directory. Empty for a file at its top.
  let folder: String
  let added: Int
  let removed: Int

  var id: String { path }
}

/// Every agent of the session, running ones first.
func agentRows(_ transcript: Transcript, locale: Locale = .current) -> [AgentRow] {
  let rows = transcript.tasks.filter { $0.kind == .agent }.map { task in
    var state = AgentRow.State.stopped
    var doing = String(localized: .agentStopped)

    // "Finished: <first line of the report>", or the bare word for an agent that reported nothing.
    func outcome(_ word: String, _ report: String?) -> String {
      [word, oneLine(report ?? "", limit: 120)].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    if task.status.isActive {
      let running = transcript.toolCalls.last { $0.parentToolUseId == task.id && $0.status == .running }
      state = .running
      doing = running.map { toolActivity($0.name, input: $0.input) } ?? String(localized: .agentThinking)
    } else if task.status == .completed {
      state = .done
      doing = outcome(String(localized: .agentFinished), task.summary)
    } else if task.status == .failed {
      state = .failed
      doing = outcome(String(localized: .agentFailed), task.error ?? task.summary)
    }

    // Progress frames replace a task's description with what it is doing, so the title comes from the Agent call.
    let title = transcript.toolCall(task.id)?.input["description"]?.string ?? task.description

    return AgentRow(
      id: task.id,
      taskId: task.taskId,
      title: title.isEmpty ? String(localized: .agentUntitled) : title,
      detail: [task.subagentType, doing].compactMap { $0 }.joined(separator: " \u{B7} "),
      state: state,
      startedAt: task.startedAt,
      duration: state == .running ? nil : task.duration ?? task.usage.map { .milliseconds($0.durationMs) },
      tokens: task.usage.map { tokenCount($0.totalTokens, locale: locale) } ?? "",
      icon: agentIcon(task.id, in: transcript)
    )
  }

  return rows.filter { $0.state == .running } + rows.filter { $0.state != .running }
}

/// The changed files in the order they were first changed, with each folder relative to `base`.
func changeRows(_ files: [ChangedFile], base: URL) -> [ChangeRow] {
  let root = base.standardizedFileURL.path

  return files.map { file in
    let url = URL(filePath: file.path)
    var folder = url.deletingLastPathComponent().standardizedFileURL.path

    if folder == root {
      folder = ""
    } else if folder.hasPrefix(root + "/") {
      folder = String(folder.dropFirst(root.count + 1))
    } else {
      folder = (folder as NSString).abbreviatingWithTildeInPath
    }

    return ChangeRow(path: file.path, name: url.lastPathComponent, folder: folder, added: file.lineDelta.added, removed: file.lineDelta.removed)
  }
}

/// What the running turn is doing: waiting on a permission request, else the CLI's own summary unless it quotes the running command, else the running tool call,
/// else the agents it waits for, else "Thinking". A session whose reply has ended stays busy while its background agents run.
func activityLine(summary: String?, isWaiting: Bool, transcript: Transcript) -> String {
  if isWaiting { return String(localized: .activityWaitingForApproval) }

  let running = transcript.turns.last?.toolCallIds.reversed().lazy.compactMap { transcript.toolCall($0) }.first { $0.status == .running }

  // The CLI's summary sometimes quotes the running command verbatim; the call's own line reads better then.
  let quoted = String((running?.input["command"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))

  if let summary, !summary.isEmpty, quoted.count < 8 || !summary.contains(quoted) { return summary }

  if let running { return toolActivity(running.name, input: running.input) }

  let agents = transcript.tasks.count { $0.kind == .agent && $0.status.isActive }

  if agents > 0 { return agents == 1 ? String(localized: .activityWaitingForAgent) : String(localized: .activityWaitingForAgents(count: agents)) }

  return String(localized: .activityThinking)
}

/// The app another process that has a session open runs in, from the CLI's entrypoint.
func ownerName(entrypoint: String?) -> String {
  switch entrypoint {
  case "cli": String(localized: .ownerTerminal)
  case "claude-desktop": String(localized: .ownerClaudeApp)
  case "claude-vscode": String(localized: .ownerVsCode)
  default: String(localized: .ownerOther)
  }
}

/// The name a model goes by in the row. The CLI's default entry is "Default (recommended)", so it takes the name of the model it resolves to.
func modelName(_ model: InitializeInfo.Model?, id: String?, among models: [InitializeInfo.Model]) -> String {
  guard let model else { return id ?? String(localized: .modelUnknown) }

  guard model.value == "default" else { return model.displayName }

  return models.first { $0.value != "default" && $0.resolvedModel == model.resolvedModel }?.displayName ?? model.displayName
}

func effortName(_ level: String) -> String {
  level == "xhigh" ? String(localized: .effortExtraHigh) : level.capitalized
}

func modeName(_ mode: PermissionMode) -> String {
  switch mode {
  case .default: String(localized: .modeAsk)
  case .acceptEdits: String(localized: .modeAcceptEdits)
  case .plan: String(localized: .modePlan)
  case .auto: String(localized: .modeAuto)
  case .bypassPermissions: String(localized: .modeBypassPermissions)
  case .dontAsk: String(localized: .modeDontAsk)
  default: mode.rawValue
  }
}

/// "18.2k tokens", or the bare count under a thousand.
func tokenCount(_ tokens: Int, locale: Locale) -> String {
  String(localized: .statusTokens(count: shortCount(tokens, locale: locale)))
}

/// "999", "54.8k", "200k", "1M": a count to at most one decimal.
func shortCount(_ count: Int, locale: Locale) -> String {
  let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)

  if count < 1000 { return "\(count)" }

  if count < 1_000_000 { return (Double(count) / 1000).formatted(style) + "k" }

  return (Double(count) / 1_000_000).formatted(style) + "M"
}

/// How long an agent has run: "48s", "2m 04s", "1h 02m".
func elapsedText(_ seconds: Int) -> String {
  let minutes = seconds / 60

  if minutes == 0 { return "\(seconds)s" }

  if minutes < 60 { return "\(minutes)m " + String(format: "%02ds", seconds % 60) }

  return "\(minutes / 60)h " + String(format: "%02dm", minutes % 60)
}

/// The bolt that marks fast mode on the model picker and the prompt's settings menu.
let fastModeImage = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: String(localized: .menuSessionFastMode))
