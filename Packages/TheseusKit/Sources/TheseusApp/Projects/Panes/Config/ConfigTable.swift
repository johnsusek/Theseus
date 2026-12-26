import AppKit
import TheseusCore
import TheseusUI

extension PaneTable where Row == ConfigRow {
  /// A config pane's table: a row per item under the column titles its section gives. Updated sorts newest first; a version or a tool
  /// count sorts up.
  static func config(_ section: ProjectsSection) -> PaneTable {
    let kind = PaneColumn<ConfigRow>.text("kind", section.kindTitle, width: 84, minimum: 70, sortsAscending: true) { $0.kind }
    let name = PaneColumn<ConfigRow>.name("name", String(localized: section == .hooks ? .projectsConfigColumnEvent : .projectsConfigColumnName), width: 160, minimum: 120, fills: false, sortsAscending: true, isDimmed: \.isOverridden, tip: \.overrideTip) { ($0.name, nil) }
    let project = PaneColumn<ConfigRow>.text("project", String(localized: .projectsColumnProject), width: 130, minimum: 100, sortsAscending: true, tip: { $0.project.map { ($0.path as NSString).abbreviatingWithTildeInPath } }) { $0.projectName }
    let detail = PaneColumn<ConfigRow>.text("detail", section.detailTitle, width: 340, minimum: 160, fills: true, sortsAscending: true, style: { label in
      // Paths and commands keep both ends when they truncate.
      if [.instructions, .mcpServers, .hooks].contains(section) { label.lineBreakMode = .byTruncatingMiddle }

      if section == .hooks { label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
    }, tip: { $0.detail.isEmpty ? nil : $0.detail }) { $0.detail }
    let note = PaneColumn<ConfigRow>.text("note", section.noteTitle, width: 100, sortsAscending: section == .plugins || section == .mcpServers, style: { $0.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }) { row in
      row.date.map { updatedText($0, now: .now) } ?? row.note
    }
    var columns = [name, kind, project, detail, note]

    // A hook reads as its event, matcher and command, then where it is set.
    if section == .hooks { columns = [name, .text("note", section.noteTitle, width: 110, minimum: 60, sortsAscending: true) { $0.note }, detail, kind, project] }

    if section == .permissions { columns = permissionColumns(section, project: project, behavior: kind) }

    // An MCP server's status reads as a symbol in a narrow column after the switches, with the status as its tip, then a checkmark
    // for a server whose tools are deferred.
    if section == .mcpServers {
      let status = PaneColumn<ConfigRow>.mark("status", section.kindTitle) { row in
        guard let symbol = ConfigRow.statusSymbol(row.category) else { return nil }

        switch row.category {
        case "connected": return Mark(symbol: symbol, tint: .systemGreen, label: row.kind)
        case "failed": return Mark(symbol: symbol, tint: .systemRed, label: row.kind)
        case "needs-auth": return Mark(symbol: symbol, tint: .systemOrange, label: row.kind)
        case "disabled": return Mark(symbol: symbol, tint: .tertiaryLabelColor, label: row.kind)
        default: return Mark(symbol: symbol, label: row.kind)
        }
      }
      let deferred = PaneColumn<ConfigRow>.mark("deferred", String(localized: .projectsConfigColumnDeferred)) { row in
        row.isDeferred ? Mark(symbol: "checkmark", label: String(localized: .projectsConfigColumnDeferred)) : nil
      }
      columns = [status, deferred, name, project, detail, note]
    }

    // A file the app does not write, such as the Mac's managed settings, holds a locked switch.
    if section == .plugins || section == .mcpServers {
      let on = PaneColumn<ConfigRow>.check("on", String(localized: .projectsConfigColumnOn), label: String(localized: .projectsConfigColumnOn)) { row in
        row.switchState.map { ($0.value.controlState, !$0.isLocked) }
      }
      columns.insert(on, at: 0)
    }

    return PaneTable(columns, autosaveName: "ProjectsConfig.\(section.rawValue)", label: section.title, empty: section.emptyTitle, order: NSSortDescriptor(key: "name", ascending: true), id: { $0.id }, typeSelect: \.name)
  }

  /// The ids of the Permissions columns each layout shows: Levels gives every settings file a column and the resolved behavior in bold,
  /// Combined the behavior and the files it comes from. Managed shows only while a managed file sets a rule.
  static func permissionColumnIds(levels: Bool, showsManaged: Bool) -> Set<String> {
    guard levels else { return ["name", "project", "kind", "detail"] }

    let files = [ClaudeConfig.Scope.user, .project, .local] + (showsManaged ? [.managed] : [])
    return Set(["name", "project", "resolved"] + files.map { "level.\($0.rawValue)" })
  }

  /// Rule in monospace, the project, a column per settings file, Resolved, then the Combined layout's Behavior and Source.
  private static func permissionColumns(_ section: ProjectsSection,project: PaneColumn<ConfigRow>, behavior: PaneColumn<ConfigRow>) -> [PaneColumn<ConfigRow>] {
    let rule = PaneColumn<ConfigRow>.text("name", String(localized: .projectsPermissionsColumnRule), width: 280, minimum: 140, fills: true, sortsAscending: true, style: { label in
      label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      label.textColor = .labelColor
    }, tip: { $0.name }) { $0.name }
    let levels = [ClaudeConfig.Scope.user, .project, .local, .managed].map { scope in
      PaneColumn<ConfigRow>.text("level.\(scope.rawValue)", section.scopeTitle(scope), width: 70, minimum: 50, sortsAscending: true) { $0.permission?.levels[scope]?.title ?? "" }
    }
    var resolved = PaneColumn<ConfigRow>.text("resolved", String(localized: .projectsPermissionsColumnResolved), width: 80, minimum: 60, sortsAscending: true, style: { label in
      label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      label.textColor = .labelColor
    }) { $0.kind }
    resolved.headerTip = String(localized: .projectsPermissionsColumnResolvedTip)
    let source = PaneColumn<ConfigRow>.text("detail", section.detailTitle, width: 140, minimum: 80, sortsAscending: true) { $0.detail }

    return [rule, project] + levels + [resolved, behavior, source]
  }
}

extension ClaudeConfig.Switch {
  var controlState: NSControl.StateValue {
    switch self {
    case .on: .on
    case .off: .off
    case .mixed: .mixed
    }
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
    if column.hasPrefix("level."), let scope = ClaudeConfig.Scope(rawValue: String(column.dropFirst("level.".count))) {
      return (first.permission?.levels[scope]?.title ?? "").localizedStandardCompare(second.permission?.levels[scope]?.title ?? "")
    }

    switch column {
    case "kind", "resolved", "status": return first.kind.localizedStandardCompare(second.kind)
    case "deferred":
      guard first.isDeferred != second.isDeferred else { return .orderedSame }

      return first.isDeferred ? .orderedAscending : .orderedDescending
    case "project": return first.projectName.localizedStandardCompare(second.projectName)
    case "detail": return first.detail.localizedStandardCompare(second.detail)
    case "note":
      guard let date = first.date, let other = second.date else { return first.note.localizedStandardCompare(second.note) }

      return date.compare(other)
    default: return first.name.localizedStandardCompare(second.name)
    }
  }
}
