import AppKit
import ClaudeWorkspace
import TheseusCore

/// The Organizer's sections, in the order the source list shows them: Overview, Doctor, and the kinds, each of which turns its part of
/// the user scope into table rows.
enum OrganizerSection: String, CaseIterable {
  case overview, doctor, instructions, skills, subagents, plugins, servers, hooks, permissions

  var title: String {
    switch self {
    case .overview: String(localized: .organizerSectionOverview)
    case .doctor: String(localized: .organizerSectionDoctor)
    case .instructions: String(localized: .organizerSectionInstructions)
    case .skills: String(localized: .organizerSectionSkills)
    case .subagents: String(localized: .organizerSectionSubagents)
    case .plugins: String(localized: .organizerSectionPlugins)
    case .servers: String(localized: .organizerSectionServers)
    case .hooks: String(localized: .organizerSectionHooks)
    case .permissions: String(localized: .organizerSectionPermissions)
    }
  }

  /// Overview and Doctor are never empty.
  var emptyTitle: String {
    switch self {
    case .overview, .doctor: ""
    case .instructions: String(localized: .organizerEmptyInstructions)
    case .skills: String(localized: .organizerEmptySkills)
    case .subagents: String(localized: .organizerEmptySubagents)
    case .plugins: String(localized: .organizerEmptyPlugins)
    case .servers: String(localized: .organizerEmptyServers)
    case .hooks: String(localized: .organizerEmptyHooks)
    case .permissions: String(localized: .organizerEmptyPermissions)
    }
  }

  var symbol: String {
    switch self {
    case .overview: "gauge.medium"
    case .doctor: "stethoscope"
    case .instructions: "doc.text"
    case .skills: "graduationcap"
    case .subagents: "person.2"
    case .plugins: "puzzlepiece.extension"
    case .servers: "server.rack"
    case .hooks: "link"
    case .permissions: "hand.raised"
    }
  }

  var columns: [OrganizerColumn] {
    switch self {
    case .overview, .doctor: []
    case .instructions: [.name, .source, .tokens, .size, .modified]
    case .skills: [.name, .source, .tokens, .uses, .lastUsed, .modified]
    case .subagents: [.name, .model, .source, .modified]
    case .plugins: [.name, .source, .version, .enabled, .contains, .uses, .lastUsed]
    case .servers: [.name, .status, .kind, .target, .tools, .tokens, .source]
    case .hooks: [.event, .matcher, .command, .source]
    case .permissions: [.rule, .behavior, .source]
    }
  }

  func rows(in scope: UserScope) -> [OrganizerRow] {
    let measured = scope.baseline != nil

    switch self {
    case .overview, .doctor:
      return []
    case .instructions:
      return scope.instructions.map { OrganizerRow(id: $0.id, values: [.name: .text($0.name), .source: .text(Self.title(of: $0.source)), .tokens: .measure($0.tokens, isMeasured: measured), .size: .size($0.size), .modified: .date($0.modified)], file: $0.file) }
    case .skills:
      return scope.skills.map { skill in
        let form = skill.file == nil ? OrganizerForm.Content(fields: [.init(.organizerColumnName, skill.name), .init(.organizerFormDescription, skill.summary)]) : nil
        return OrganizerRow(id: skill.id, values: [.name: .text(skill.name), .source: .text(Self.title(of: skill.source)), .tokens: .measure(skill.tokens, isMeasured: measured), .uses: .number(skill.uses), .lastUsed: .date(skill.lastUsed), .modified: .modified(skill.modified)], file: skill.file, form: form)
      }
    case .subagents:
      return scope.subagents.map { agent in
        let form = agent.file == nil ? OrganizerForm.Content(fields: [.init(.organizerColumnName, agent.name), .init(.organizerColumnModel, agent.model), .init(.organizerFormDescription, agent.summary)]) : nil
        return OrganizerRow(id: agent.id, values: [.name: .text(agent.name), .model: .text(agent.model), .source: .text(Self.title(of: agent.source)), .modified: .modified(agent.modified)], file: agent.file, form: form)
      }
    case .plugins:
      return scope.plugins.map { plugin in
        let source = plugin.marketplace ?? String(localized: .organizerSourceClaudeAI)
        return OrganizerRow(id: plugin.id, values: [.name: .text(plugin.name), .source: .text(source), .version: .text(plugin.version), .enabled: .check(plugin.isEnabled), .contains: .text(Self.phrase(plugin.contents)), .uses: .number(plugin.uses), .lastUsed: .date(plugin.lastUsed)], file: plugin.file)
      }
    case .servers:
      return scope.servers.map { server in
        let values: [OrganizerColumn: OrganizerRow.Value] = [.name: .text(server.name), .status: .status(server.status), .kind: .text(Self.title(of: server.kind)), .target: .text(Self.target(of: server)), .tools: .measure(server.tools?.count, isMeasured: server.status != nil), .tokens: .measure(server.tokens, isMeasured: measured), .source: .text(Self.title(of: server.source))]
        return OrganizerRow(id: server.id, values: values, form: OrganizerForm.Content(server))
      }
    case .hooks:
      return scope.hooks.map { OrganizerRow(id: $0.id, values: [.event: .text($0.event), .matcher: .text($0.matcher), .command: .text($0.command), .source: .text(Self.title(of: $0.source))], file: $0.file) }
    case .permissions:
      return scope.permissions.map { OrganizerRow(id: $0.id, values: [.rule: .text($0.rule), .behavior: .text(Self.title(of: $0.behavior)), .source: .text(Self.title(of: $0.source))], file: $0.file) }
    }
  }

  static func title(of source: UserScope.Source) -> String {
    switch source {
    case .personal: String(localized: .organizerSourcePersonal)
    case .claudeAI: String(localized: .organizerSourceClaudeAI)
    case .managed: String(localized: .organizerSourceManaged)
    case .builtIn: String(localized: .organizerSourceBuiltIn)
    case .plugin(let name): name
    }
  }

  static func title(of kind: UserScope.Server.Kind) -> String {
    switch kind {
    case .stdio: String(localized: .organizerKindStdio)
    case .http: String(localized: .organizerKindHttp)
    case .sse: String(localized: .organizerKindSse)
    }
  }

  private static func title(of behavior: UserScope.Permission.Behavior) -> String {
    switch behavior {
    case .allow: String(localized: .organizerBehaviorAllow)
    case .ask: String(localized: .organizerBehaviorAsk)
    case .deny: String(localized: .organizerBehaviorDeny)
    case .directory: String(localized: .organizerBehaviorDirectory)
    }
  }

  /// The command and its arguments, or the address.
  static func target(of server: UserScope.Server) -> String { server.kind == .stdio ? ([server.command] + server.arguments).joined(separator: " ") : server.address }

  /// Such as "2 skills, 1 subagent", leaving out what the plugin has none of.
  private static func phrase(_ contents: UserScope.Plugin.Contents) -> String {
    let parts = [
      contents.skills > 0 ? String(localized: .organizerContainsSkills(count: contents.skills)) : nil,
      contents.subagents > 0 ? String(localized: .organizerContainsSubagents(count: contents.subagents)) : nil,
      contents.hooks > 0 ? String(localized: .organizerContainsHooks(count: contents.hooks)) : nil,
      contents.servers > 0 ? String(localized: .organizerContainsServers(count: contents.servers)) : nil
    ]

    return parts.compactMap(\.self).joined(separator: ", ")
  }
}

/// A table column, named by the key its sort descriptor uses.
enum OrganizerColumn: String {
  case name, source, size, modified, uses, lastUsed, model, version, enabled, contains, kind, target, event, matcher, command, rule, behavior, tokens, status, tools

  var title: String {
    switch self {
    case .name: String(localized: .organizerColumnName)
    case .source: String(localized: .organizerColumnSource)
    case .size: String(localized: .organizerColumnSize)
    case .modified: String(localized: .organizerColumnModified)
    case .uses: String(localized: .organizerColumnUses)
    case .lastUsed: String(localized: .organizerColumnLastUsed)
    case .model: String(localized: .organizerColumnModel)
    case .version: String(localized: .organizerColumnVersion)
    case .enabled: String(localized: .organizerColumnEnabled)
    case .contains: String(localized: .organizerColumnContains)
    case .kind: String(localized: .organizerColumnKind)
    case .target: String(localized: .organizerColumnTarget)
    case .event: String(localized: .organizerColumnEvent)
    case .matcher: String(localized: .organizerColumnMatcher)
    case .command: String(localized: .organizerColumnCommand)
    case .rule: String(localized: .organizerColumnRule)
    case .behavior: String(localized: .organizerColumnBehavior)
    case .tokens: String(localized: .organizerColumnTokens)
    case .status: String(localized: .organizerColumnStatus)
    case .tools: String(localized: .organizerColumnTools)
    }
  }

  /// Text columns that hold long values start wide; numbers, dates and marks start narrow.
  var width: CGFloat {
    switch self {
    case .name, .rule: 200
    case .target, .command, .contains: 220
    case .uses, .size, .enabled, .version, .tokens, .tools: 70
    default: 110
    }
  }

  var isTrailing: Bool { [.size, .uses, .tokens, .tools].contains(self) }
}

/// One row of a kind's table: its values by column, and what the detail shows for it.
struct OrganizerRow {
  enum Value {
    /// `date` reads Never when nil, `modified` blank; `measure` is blank until the probe answers and a dash when it had nothing.
    case text(String), number(Int), size(Int), date(Date?), modified(Date?), check(Bool), status(String?)
    case measure(Int?, isMeasured: Bool)

    var text: String {
      switch self {
      case .text(let text): text
      case .number(let number): number.formatted()
      case .size(let size): size.formatted(.byteCount(style: .file))
      case .date(let date): date.map { updatedText($0, now: .now) } ?? String(localized: .organizerNever)
      case .modified(let date): date.map { updatedText($0, now: .now) } ?? ""
      case .check: ""
      case .status(let status): status.map { serverStatusStyle($0).title ?? String(localized: .organizerConnected) } ?? ""
      case .measure(let number, let isMeasured): number?.formatted() ?? (isMeasured ? String(localized: .organizerNoValue) : "")
      }
    }

    func precedes(_ other: Value) -> Bool {
      switch (self, other) {
      case (.text(let left), .text(let right)), (.status(let left?), .status(let right?)): left.localizedStandardCompare(right) == .orderedAscending
      case (.status(let left), .status(let right)): left == nil && right != nil
      case (.number(let left), .number(let right)), (.size(let left), .size(let right)): left < right
      case (.measure(let left, _), .measure(let right, _)): (left ?? -1) < (right ?? -1)
      case (.date(let left), .date(let right)), (.modified(let left), .modified(let right)): (left ?? .distantPast) < (right ?? .distantPast)
      case (.check(let left), .check(let right)): !left && right
      default: false
      }
    }
  }

  let id: String
  let values: [OrganizerColumn: Value]
  var file: URL?
  /// What a row with no file to show, a server or a built-in, shows in its place.
  var form: OrganizerForm.Content?
}
