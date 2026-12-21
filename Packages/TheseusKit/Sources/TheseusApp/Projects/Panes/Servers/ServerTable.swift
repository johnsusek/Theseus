import AppKit
import TheseusCore

extension PaneTable where Row == ProjectsServer {
  /// The Servers pane's table: a row per server with its state, its project, its command and its port. A launch.json that can't be
  /// read says why under Command.
  static func servers() -> PaneTable {
    let columns: [PaneColumn<ProjectsServer>] = [
      .name("name", String(localized: .projectsColumnName), width: 120) { ($0.name, $0.mark) },
      .text("project", String(localized: .projectsColumnProject), width: 100, tip: { ($0.project.path as NSString).abbreviatingWithTildeInPath }) { $0.projectName },
      .text("command", String(localized: .projectsColumnCommand), width: 120, fills: true, style: { label in
        label.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
      }, tip: { $0.problem ?? $0.command }) { $0.problem ?? $0.command },
      .text("port", String(localized: .projectsColumnPort), width: 50, style: { $0.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }) { $0.port }
    ]

    return PaneTable(columns, autosaveName: "ProjectsServers", label: String(localized: .projectsSectionServers), empty: String(localized: .serverNone), id: { $0.id }, typeSelect: \.name)
  }
}
