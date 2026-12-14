import AppKit
import ClaudeEngine

/// A slash command the user's own folders, a plugin or claude.ai provide. The CLI ends such a command's description with its source,
/// and leaves its own built-in commands without one.
struct MenuSkill {
  enum Group: CaseIterable {
    case project, personal, plugins, synced

    var title: String {
      switch self {
      case .project: String(localized: .skillsGroupProject)
      case .personal: String(localized: .skillsGroupPersonal)
      case .plugins: String(localized: .skillsGroupPlugins)
      case .synced: String(localized: .skillsGroupSynced)
      }
    }
  }

  /// The full name the CLI runs, such as `typesafe:typesafe-ai`.
  let name: String
  let summary: String
  let takesArguments: Bool
  let group: Group
  /// The name after its plugin's prefix.
  var title: String { String(name.split(separator: ":").last ?? Substring(name)) }

  init?(_ command: SlashCommand) {
    let sources: [(String, Group)] = [(" (project)", .project), (" (user)", .personal), (" (claude.ai sync)", .synced)]

    if let (suffix, group) = sources.first(where: { command.description.hasSuffix($0.0) }) {
      self.group = group
      summary = String(command.description.dropLast(suffix.count))
    } else {
      guard command.name.contains(":") else { return nil }

      group = .plugins
      summary = command.description
    }

    name = command.name
    takesArguments = !command.argumentHint.isEmpty
  }
}

/// Fills the Skills menu from the conversation in front when it opens: the running session's commands, else the last ones a session
/// in the same project reported.
final class SkillsMenuDelegate: NSObject, NSMenuDelegate {
  private var lastReported: [String: [SlashCommand]] = [:]

  @MainActor
  func menuNeedsUpdate(_ menu: NSMenu) {
    let conversation = frontConversation()
    var items: [NSMenuItem] = []

    if let conversation {
      let project = conversation.project.standardizedFileURL.path
      let live = conversation.session?.live ?? conversation.app.workspace.projects.first { $0.path.standardizedFileURL.path == project }?.sessions.compactMap(\.live).first { $0.initializeInfo != nil }

      if let commands = live?.initializeInfo?.commands { lastReported[project] = commands }

      let skills = (lastReported[project] ?? []).compactMap(MenuSkill.init).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
      let waits = conversation.content.prompt.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

      for group in MenuSkill.Group.allCases {
        let members = skills.filter { $0.group == group }
        guard !members.isEmpty else { continue }

        if !items.isEmpty { items.append(.separator()) }

        items.append(.sectionHeader(title: group.title))
        items += members.map { skill in
          let item = NSMenuItem(title: skill.title + (waits && skill.takesArguments ? "…" : ""), action: #selector(ConversationController.runSkill(_:)), keyEquivalent: "")
          item.target = conversation
          item.representedObject = skill
          item.toolTip = skill.summary
          return item
        }
      }
    }

    if items.isEmpty { items = [NSMenuItem(title: String(localized: .skillsEmpty), action: nil, keyEquivalent: "")] }

    menu.items = items
  }
}
