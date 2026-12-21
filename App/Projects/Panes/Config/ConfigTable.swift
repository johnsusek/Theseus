import AppKit
import TheseusCore

extension PaneTable where Row == ConfigRow {
  /// A config pane's table: a row per item under the column titles its section gives. Updated sorts newest first; a version or a tool
  /// count sorts up.
  static func config(_ section: ProjectsSection) -> PaneTable {
    // A connected MCP server shows a checkmark in place of its status.
    let kind: PaneColumn<ConfigRow> = section == .mcpServers
      ? .name("kind", section.kindTitle, width: 84, minimum: 70, fills: false, sortsAscending: true) { $0.category == "connected" ? ("", Mark(symbol: "checkmark", tint: .systemGreen, label: $0.kind)) : ($0.kind, nil) }
      : .text("kind", section.kindTitle, width: 84, minimum: 70, sortsAscending: true) { $0.kind }
    let name = PaneColumn<ConfigRow>.name("name", String(localized: section == .hooks ? .projectsConfigColumnEvent : .projectsConfigColumnName), width: 200, minimum: 140, sortsAscending: true) { ($0.name, Mark(symbol: section.symbol)) }
    let project = PaneColumn<ConfigRow>.text("project", String(localized: .projectsColumnProject), width: 160, minimum: 100, sortsAscending: true, tip: { $0.project.map { ($0.path as NSString).abbreviatingWithTildeInPath } }) { $0.projectName }
    let detail = PaneColumn<ConfigRow>.text("detail", section.detailTitle, width: 340, minimum: 160, fills: true, sortsAscending: true, style: { label in
      // Paths and commands keep both ends when they truncate.
      if [.instructions, .mcpServers, .hooks].contains(section) { label.lineBreakMode = .byTruncatingMiddle }

      if section == .hooks { label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
    }, tip: { $0.detail.isEmpty ? nil : $0.detail }) { $0.detail }
    var columns = [name, kind, project, detail, .text("note", section.noteTitle, width: 70, sortsAscending: section == .plugins || section == .mcpServers, style: { $0.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }) { row in
      row.date.map { updatedText($0, now: .now) } ?? row.note
    }]

    // A hook reads as its event, matcher and command, then where it is set.
    if section == .hooks { columns = [name, .text("note", section.noteTitle, width: 110, minimum: 60, sortsAscending: true) { $0.note }, detail, kind, project] }

    return PaneTable(columns, autosaveName: "ProjectsConfig.\(section.rawValue)", label: section.title, empty: section.emptyTitle, order: NSSortDescriptor(key: "name", ascending: true), id: { $0.id }, typeSelect: \.name)
  }
}

extension ConfigRow {
  /// `rows` in `order`, a column's id and direction, then by name and project to break ties.
  static func sorted(_ rows: [ConfigRow], by order: NSSortDescriptor?) -> [ConfigRow] {
    guard let order, let key = order.key else { return rows }

    return rows.sorted { first, second in
      for column in [key, "name", "project"] {
        let result = compare(first, second, by: column)

        if result != .orderedSame { return (result == .orderedAscending) == order.ascending }
      }

      return false
    }
  }

  private static func compare(_ first: ConfigRow, _ second: ConfigRow, by column: String) -> ComparisonResult {
    switch column {
    case "kind": return first.kind.localizedStandardCompare(second.kind)
    case "project": return first.projectName.localizedStandardCompare(second.projectName)
    case "detail": return first.detail.localizedStandardCompare(second.detail)
    case "note":
      guard let date = first.date, let other = second.date else { return first.note.localizedStandardCompare(second.note) }

      return date.compare(other)
    default: return first.name.localizedStandardCompare(second.name)
    }
  }
}
