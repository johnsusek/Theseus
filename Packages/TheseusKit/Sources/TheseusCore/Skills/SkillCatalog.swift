import ClaudeWorkspace
import Foundation

/// Joins a snapshot's two lists into skills. What the CLI reports is the source of truth; disk is read only for frontmatter, and for the file of a
/// skill only the user can run, which the CLI reports without a path.
public enum SkillCatalog {
  /// The project's skills, sorted by group and then title: every one Claude can load, then the user-only commands the CLI did not build in.
  public static func skills(from snapshot: SkillSnapshot, project: URL, config: URL = ClaudePaths.configDirectory) -> [Skill] {
    let commands = Dictionary(snapshot.commands.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    let loadableNames = Set(snapshot.loadable.map(\.name))
    var skills: [Skill] = []

    for loadable in snapshot.loadable {
      let command = commands[loadable.name]
      let file = loadable.path.map { URL(filePath: $0) }
      skills.append(skill(loadable.name, group: Skill.Group(source: loadable.source), file: file, command: command, loadable: true))
    }

    for command in snapshot.commands where !command.builtin && !loadableNames.contains(command.name) {
      let found = userOnlyFile(command.name, project: project, config: config)
      skills.append(skill(command.name, group: found?.group ?? .other, file: found?.file, command: command, loadable: false))
    }

    return skills.sorted { ($0.group, $0.title.lowercased()) < ($1.group, $1.title.lowercased()) }
  }

  /// Everything the user can run with a slash, sorted as `skills(from:)` sorts: the skills they can run, and the CLI's own commands the
  /// prompt's `/` menu lists, under Built-in. A built-in skill the menu hides is left out too.
  public static func commands(from snapshot: SkillSnapshot, project: URL, config: URL = ClaudePaths.configDirectory) -> [Skill] {
    let builtIns = SlashCompletion.listed(in: snapshot).map { command in
      let description = command.description.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
      return Skill(name: command.name, group: .builtIn, file: nil, description: description, argumentHint: command.argumentHint, aliases: command.aliases, userInvocable: true, modelInvocable: false, arguments: Skill.argumentNames(hint: command.argumentHint), namesArguments: false)
    }

    let runnable = skills(from: snapshot, project: project, config: config).filter { $0.userInvocable && !($0.group == .builtIn && SlashCompletion.hidden.contains($0.name)) }
    return (runnable + builtIns).sorted { ($0.group, $0.title.lowercased()) < ($1.group, $1.title.lowercased()) }
  }

  private static func skill(_ name: String, group: Skill.Group, file: URL?, command: SkillSnapshot.Command?, loadable: Bool) -> Skill {
    let fields = file.map(readFrontmatter) ?? [:]
    var description = fields["description"] ?? ""

    if let more = fields["when_to_use"], !more.isEmpty { description += description.isEmpty ? more : " \(more)" }

    if description.isEmpty { description = command.map { stripSuffix($0.description) } ?? "" }

    let hint = fields["argument-hint"] ?? command?.argumentHint ?? ""
    let declared = Skill.argumentNames(declared: fields["arguments"] ?? "")
    let userInvocable = command != nil && fields["user-invocable"] != "false"
    let modelInvocable = loadable && fields["disable-model-invocation"] != "true"
    let arguments = declared.isEmpty ? Skill.argumentNames(hint: hint) : declared
    return Skill(name: name, group: group, file: file, description: description, argumentHint: hint, aliases: command?.aliases ?? [], userInvocable: userInvocable, modelInvocable: modelInvocable, arguments: arguments, namesArguments: !declared.isEmpty)
  }

  /// The CLI ends a user command's description with where it came from, such as ` (user)`.
  private static func stripSuffix(_ description: String) -> String {
    for suffix in [" (user)", " (project)", " (claude.ai sync)"] where description.hasSuffix(suffix) { return String(description.dropLast(suffix.count)) }

    return description
  }

  private static func userOnlyFile(_ name: String, project: URL, config claude: URL) -> (file: URL, group: Skill.Group)? {
    // The CLI names a command in a subfolder of commands with a colon, such as `frontend:component`.
    let command = name.replacingOccurrences(of: ":", with: "/")
    let candidates: [(URL, Skill.Group)] = [
      (claude.appending(path: "skills/\(name)/SKILL.md"), .personal),
      (claude.appending(path: "commands/\(command).md"), .personal),
      (project.appending(path: ".claude/skills/\(name)/SKILL.md"), .project),
      (project.appending(path: ".claude/commands/\(command).md"), .project)
    ]

    return candidates.first { FileManager.default.fileExists(atPath: $0.0.path) }.map { (file: $0.0, group: $0.1) }
  }

  private static func readFrontmatter(_ url: URL) -> [String: String] {
    do {
      return frontmatter(of: try String(contentsOf: url, encoding: .utf8))
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    } catch {
      log.error("Could not read the skill \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return [:]
    }
  }
}
