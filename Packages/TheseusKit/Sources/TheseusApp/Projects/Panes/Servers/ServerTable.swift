import AppKit

extension PaneTable where Row == ProjectsServer {
  /// The Run pane's table: a row per server or task with its kind, its state, its project, its command and a server's port. A
  /// launch.json or tasks.json that can't be read says why under Command.
  static func servers() -> PaneTable {
    var kind = PaneColumn<ProjectsServer>.mark("kind", String(localized: .projectsRunColumnKind)) { $0.kindMark }
    // The rows keep their files' order.
    kind.sortsAscending = nil
    let columns: [PaneColumn<ProjectsServer>] = [
      kind,
      .name("name", String(localized: .projectsColumnName), width: 120) { ($0.name, $0.mark) },
      .text("project", String(localized: .projectsColumnProject), width: 100, tip: { ($0.project.path as NSString).abbreviatingWithTildeInPath }) { $0.projectName },
      .text("command", String(localized: .projectsColumnCommand), width: 120, fills: true, style: { label in
        label.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
      }, tip: { $0.problem ?? $0.entry.command }) { $0.problem ?? $0.entry.command },
      .text("port", String(localized: .projectsColumnPort), width: 50, style: { $0.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }) { $0.port }
    ]

    return PaneTable(columns, autosaveName: "ProjectsRun", label: String(localized: .projectsSectionRun), empty: String(localized: .sidebarRunNone), id: { $0.id }, typeSelect: \.name)
  }
}
