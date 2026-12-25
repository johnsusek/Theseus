import AppKit
import TheseusCore

extension PaneTable where Row == CoachRow {
  /// The Coach pane's advice: each piece with its kind's mark, what it says and its kind, in the report's order.
  static func advice() -> PaneTable {
    let columns: [PaneColumn<CoachRow>] = [
      .name("advice", String(localized: .projectsCoachColumnAdvice), width: 280, minimum: 120, fills: false) { ($0.title, $0.advice?.kind.mark) },
      .text("summary", String(localized: .projectsCoachColumnSummary), width: 300, minimum: 120, fills: true, style: { $0.textColor = .labelColor }, tip: { $0.advice?.line }) { $0.advice?.line ?? "" },
      .text("kind", String(localized: .projectsCoachColumnKind), width: 140, minimum: 80) { $0.advice?.kind.title ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsCoachAdvice", label: String(localized: .projectsCoachViewAdvice), empty: String(localized: .projectsCoachNone), id: { $0.id }, typeSelect: \.title)
  }

  /// The conversations the report counted: each after how it came out, with its friction, its tool errors and interruptions, its
  /// project and when it started, newest first until a header click.
  static func conversations() -> PaneTable {
    let digits: @MainActor (NSTextField) -> Void = { label in
      label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      label.alignment = .right
    }
    // A count of nothing shows as nothing, so the rows with errors stand out.
    let count: @Sendable (Int?) -> String = { number in number.flatMap { $0 > 0 ? $0.formatted() : nil } ?? "" }
    let columns: [PaneColumn<CoachRow>] = [
      .mark("outcome", String(localized: .projectsCoachColumnOutcome)) { $0.session?.outcomeMark },
      .text("conversation", String(localized: .projectsCoachColumnConversation), width: 280, minimum: 120, fills: true, sortsAscending: true, style: { $0.textColor = .labelColor }, tip: { $0.session?.judgment?.goal ?? $0.title }) { $0.title },
      .text("friction", String(localized: .projectsCoachColumnFriction), width: 200, minimum: 80, sortsAscending: false, style: { $0.textColor = .labelColor }, tip: { $0.session?.frictionText }) { $0.session?.frictionText ?? "" },
      .text("toolErrors", String(localized: .projectsCoachColumnToolErrors), width: 80, sortsAscending: false, style: digits) { count($0.session?.toolErrors) },
      .text("interruptions", String(localized: .projectsCoachColumnInterruptions), width: 90, sortsAscending: false, style: digits) { count($0.session?.interruptions) },
      .text("project", String(localized: .projectsColumnProject), width: 120, minimum: 80, sortsAscending: true, tip: { $0.session.map { ($0.project as NSString).abbreviatingWithTildeInPath } }) { $0.session?.projectName ?? "" },
      .text("started", String(localized: .projectsCoachColumnStarted), width: 110, minimum: 80, sortsAscending: false, tip: { $0.session?.start?.formatted(date: .abbreviated, time: .shortened) }) { $0.session?.start.map { updatedText($0, now: .now) } ?? "" }
    ]

    return PaneTable(columns, autosaveName: "ProjectsCoachConversations", label: String(localized: .projectsCoachViewConversations), empty: String(localized: .projectsCoachConversationsNone), order: NSSortDescriptor(key: "started", ascending: false), id: { $0.id }, typeSelect: \.title)
  }
}
