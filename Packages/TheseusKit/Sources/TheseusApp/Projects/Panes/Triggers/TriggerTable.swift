import AppKit
import TheseusCore
import Triggers

/// A trigger file of one project as the Triggers pane lists it, read when the row is made.
struct ProjectsTrigger {
  let project: URL
  let projectName: String
  let item: TriggerItem
  let agentOn: Bool

  var id: String { item.path }
  /// The conversation of the newest run that started one.
  var latestSession: String? { item.runs.first { $0.session != nil }?.session }
}

extension PaneTable where Row == ProjectsTrigger {
  /// The Triggers pane's table: a row per trigger with its event, its project, what it waits for or why it can't run, as the project's
  /// Triggers list says, and when it last ran.
  static func triggers() -> PaneTable {
    let columns: [PaneColumn<ProjectsTrigger>] = [
      .name("name", String(localized: .projectsColumnName), width: 200, fills: false) { ($0.item.name, $0.item.mark(agentOn: $0.agentOn)) },
      .text("project", String(localized: .projectsColumnProject), width: 100, tip: { ($0.project.path as NSString).abbreviatingWithTildeInPath }) { $0.projectName },
      .text("status", String(localized: .projectsColumnStatus), width: 120, fills: true, tip: { triggerStateText($0.item, agentOn: $0.agentOn) }) { triggerStateText($0.item, agentOn: $0.agentOn) },
      .text("lastRun", String(localized: .projectsColumnLastRun), width: 100, tip: { trigger in
        trigger.item.runs.first.map { String(localized: .triggerRunRow(outcome: $0.outcome.title, time: $0.started.formatted(date: .abbreviated, time: .shortened))) }
      }) { trigger in trigger.item.runs.first.map { updatedText($0.started, now: .now) } ?? String(localized: .projectsTriggersNever) }
    ]

    return PaneTable(columns, autosaveName: "ProjectsTriggers", label: String(localized: .projectsSectionTriggers), empty: String(localized: .triggersEmpty), id: { $0.id }, typeSelect: \.item.name)
  }
}
