import AppKit
import TheseusCore
import TheseusUI

/// How the Doctor pane names and explains a problem.
extension DoctorProblem {
  var title: String {
    switch kind {
    case .claudeMissing: String(localized: .projectsDoctorClaudeMissingTitle)
    case .settingsUnreadable: String(localized: .projectsDoctorSettingsUnreadableTitle)
    case .stateUnreadable: String(localized: .projectsDoctorStateUnreadableTitle)
    case .pluginListUnreadable: String(localized: .projectsDoctorPluginListUnreadableTitle)
    case .mcpConfigUnreadable: String(localized: .projectsDoctorMcpConfigUnreadableTitle)
    case .launchUnreadable: String(localized: .projectsDoctorLaunchUnreadableTitle)
    case .serverCommandMissing: String(localized: .projectsDoctorServerCommandMissingTitle)
    case .launchCommandMissing: String(localized: .projectsDoctorLaunchCommandMissingTitle)
    case .pluginNotInstalled: String(localized: .projectsDoctorPluginNotInstalledTitle)
    case .pluginMissing: String(localized: .projectsDoctorPluginMissingTitle)
    case .brokenLink: String(localized: .projectsDoctorBrokenLinkTitle)
    case .skillFileMissing: String(localized: .projectsDoctorSkillFileMissingTitle)
    case .frontmatterUnclosed: String(localized: .projectsDoctorFrontmatterUnclosedTitle)
    case .agentIncomplete: String(localized: .projectsDoctorAgentIncompleteTitle)
    case .sharedName: String(localized: .projectsDoctorSharedNameTitle)
    case .claudeDuplicate: String(localized: .projectsDoctorClaudeDuplicateTitle)
    case .importMissing: String(localized: .projectsDoctorImportMissingTitle)
    case .memoryLinkMissing: String(localized: .projectsDoctorMemoryLinkMissingTitle)
    case .serverNeedsSignIn: String(localized: .projectsDoctorServerNeedsSignInTitle)
    }
  }

  /// What the problem does to Claude.
  var explanation: String {
    switch kind {
    case .claudeMissing: String(localized: .projectsDoctorClaudeMissingExplanation)
    case .settingsUnreadable: String(localized: .projectsDoctorSettingsUnreadableExplanation)
    case .stateUnreadable: String(localized: .projectsDoctorStateUnreadableExplanation)
    case .pluginListUnreadable: String(localized: .projectsDoctorPluginListUnreadableExplanation)
    case .mcpConfigUnreadable: String(localized: .projectsDoctorMcpConfigUnreadableExplanation)
    case .launchUnreadable: String(localized: .projectsDoctorLaunchUnreadableExplanation)
    case .serverCommandMissing: String(localized: .projectsDoctorServerCommandMissingExplanation)
    case .launchCommandMissing: String(localized: .projectsDoctorLaunchCommandMissingExplanation)
    case .pluginNotInstalled: String(localized: .projectsDoctorPluginNotInstalledExplanation)
    case .pluginMissing: String(localized: .projectsDoctorPluginMissingExplanation)
    case .brokenLink: String(localized: .projectsDoctorBrokenLinkExplanation)
    case .skillFileMissing: String(localized: .projectsDoctorSkillFileMissingExplanation)
    case .frontmatterUnclosed: String(localized: .projectsDoctorFrontmatterUnclosedExplanation)
    case .agentIncomplete: String(localized: .projectsDoctorAgentIncompleteExplanation)
    case .sharedName: String(localized: .projectsDoctorSharedNameExplanation)
    case .claudeDuplicate: String(localized: .projectsDoctorClaudeDuplicateExplanation)
    case .importMissing: String(localized: .projectsDoctorImportMissingExplanation)
    case .memoryLinkMissing: String(localized: .projectsDoctorMemoryLinkMissingExplanation)
    case .serverNeedsSignIn: String(localized: .projectsDoctorServerNeedsSignInExplanation)
    }
  }

  /// The section that holds what the problem is about, nil when none does.
  var section: ProjectsSection? {
    switch area {
    case .skills: .skills
    case .plugins: .plugins
    case .mcpServers: .mcpServers
    case .servers: .run
    case .instructions: .instructions
    case .memories: .memories
    case .agents: .agents
    case .installation, .settings: nil
    }
  }

  var areaTitle: String {
    switch area {
    case .installation: String(localized: .projectsDoctorAreaInstallation)
    case .settings: String(localized: .projectsDoctorAreaSettings)
    default: section?.title ?? ""
    }
  }

  var projectTitle: String { project?.lastPathComponent ?? String(localized: .projectsDoctorAllProjects) }

  var reasonText: String? {
    switch reason {
    case .text(let text): text
    case .trailingComma(let line): String(localized: .projectsDoctorReasonTrailingComma(line: line))
    case .notObject: String(localized: .projectsDoctorReasonNotObject)
    case nil: nil
    }
  }

  /// The file or entry behind the problem, with the reason under it.
  var detail: String { [text, reasonText].compactMap { $0 }.joined(separator: "\n\n") }

  /// The draft a fix conversation starts with: the problem, then the file and the reason as they are.
  var prompt: String {
    // Every copy of claude is the fact, not only the first, which is the file.
    let files = kind == .claudeDuplicate ? text : file.map { file in
      let path = displayPath(file.path)
      // The conversation starts in the project, so Claude finds the file without the name the path shows first.
      return canReveal(file) ? path : path.split(separator: "/").dropFirst().joined(separator: "/")
    }
    let facts = [files, reasonText].compactMap { $0 }
    var parts = [String(localized: .projectsDoctorPrompt(title: title, item: item, explanation: explanation))]

    if !facts.isEmpty { parts.append(facts.joined(separator: "\n")) }

    return parts.joined(separator: "\n\n")
  }

  /// A red octagon for an error, a yellow triangle for a warning.
  var mark: Mark {
    guard kind.isError else { return Mark(symbol: "exclamationmark.triangle.fill", tint: .systemYellow, label: String(localized: .projectsDoctorWarning)) }

    return Mark(symbol: "xmark.octagon.fill", tint: .systemRed, label: String(localized: .projectsDoctorError))
  }
}

/// "2 errors, 3 warnings", or nothing when there are no problems.
func doctorLine(_ problems: [DoctorProblem]) -> String {
  let errors = problems.filter(\.kind.isError).count
  var parts: [String] = []

  if errors > 0 { parts.append(String(localized: .projectsDoctorErrors(count: errors))) }

  if problems.count > errors { parts.append(String(localized: .projectsDoctorWarnings(count: problems.count - errors))) }

  return parts.formatted(.list(type: .and, width: .narrow))
}
