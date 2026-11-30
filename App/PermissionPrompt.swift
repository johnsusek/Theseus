import ClaudeEngine
import Foundation

/// What a permission card says: a title, what the tool would do, and the words for its checkbox and buttons.
struct PermissionPrompt: Equatable {
  enum Body: Equatable {
    /// Patch lines, each starting with a space, `+` or `-`.
    case diff([String])
    case code(String)
    case markdown(String)
    case text(String)
  }

  var title: String
  var symbol: String
  var body: Body
  /// The label for saving the CLI's suggested rules with the answer. Nil when it suggested none.
  var checkbox: String?
  var allowTitle = String(localized: .permissionAllow)
  var denyTitle = String(localized: .permissionDeny)
  var isPlan = false

  init(toolName: String, displayName: String?, input: JSONValue, description: String?, suggestions: [PermissionUpdate], projectName: String, fileExists: Bool) {
    let file = toolPath(toolName, input: input).map { URL(filePath: $0).lastPathComponent } ?? ""
    checkbox = suggestionLabel(suggestions, projectName: projectName)

    switch toolName {
    case "ExitPlanMode":
      title = String(localized: .permissionPlanTitle)
      symbol = "list.bullet.clipboard"
      body = .markdown(input["plan"]?.string ?? "")
      allowTitle = String(localized: .permissionPlanApprove)
      denyTitle = String(localized: .permissionPlanKeepPlanning)
      isPlan = true
      // Approving a plan sets the mode to continue in, so there are no suggested rules to save with it.
      checkbox = nil
    case "Edit", "MultiEdit", "NotebookEdit":
      let edits = input["edits"]?.array ?? [input]
      title = String(localized: .permissionEditTitle(file: file))
      symbol = "pencil.line"
      body = .diff(edits.flatMap { editLines(old: $0["old_string"]?.string ?? "", new: $0["new_string"]?.string ?? $0["new_source"]?.string ?? "") })
    case "Write":
      title = String(localized: fileExists ? .permissionWriteReplace(file: file) : .permissionWriteCreate(file: file))
      symbol = "doc.badge.plus"
      body = .code((input["content"]?.string ?? "").trimmingCharacters(in: .newlines))
    case "mcp__theseus__set_permission_mode":
      let mode = input["mode"]?.string.map(PermissionMode.init(rawValue:))
      title = String(localized: .permissionModeTitle(mode: mode.map(modeName) ?? String(localized: .permissionModeAnother)))
      symbol = "lock.shield"
      body = .text(input["reason"]?.string ?? "")
      allowTitle = String(localized: .permissionModeSwitch)
      // A saved rule would let the model change its own permissions without asking again.
      checkbox = nil
    case "mcp__theseus__set_control":
      let directory = input["directory"]?.string.map { "cd \($0)\n" } ?? ""
      title = String(localized: .permissionControlTitle(control: input["title"]?.string ?? input["id"]?.string ?? ""))
      symbol = "switch.2"
      body = .code(directory + (input["command"]?.string ?? "").trimmingCharacters(in: .newlines))
      allowTitle = String(localized: .permissionControlSave)
      checkbox = nil
    case "Bash":
      title = String(localized: .permissionBashTitle)
      symbol = "terminal"
      body = .code((input["command"]?.string ?? "").trimmingCharacters(in: .newlines))
    default:
      title = String(localized: .permissionToolTitle(tool: displayName ?? toolDisplayName(toolName)))
      symbol = "hand.raised"
      body = .text(description ?? readableJSON(input))
    }
  }
}

extension PermissionPrompt {
  init(_ request: PermissionRequest, projectName: String) {
    let exists = request.input["file_path"]?.string.map { FileManager.default.fileExists(atPath: $0) } ?? false
    self.init(toolName: request.toolName, displayName: request.displayName, input: request.input, description: request.description, suggestions: request.suggestions, projectName: projectName, fileExists: exists)
  }
}

/// What Allow or Deny on a card sends back. `always` saves the rules the CLI suggested.
func permissionDecision(for request: PermissionRequest, allow: Bool, always: Bool) -> PermissionDecision {
  if request.plan != nil { return allow ? .approvePlan() : .rejectPlan(feedback: "Keep planning. The user did not approve this plan.") }

  if allow { return .allow(updatedPermissions: always ? request.suggestions : []) }

  return .deny(message: "The user denied this request.")
}

/// An edit as patch lines: the lines both strings start and end with are context, the rest are removed and added.
func editLines(old: String, new: String) -> [String] {
  let oldLines = old.isEmpty ? [] : old.components(separatedBy: "\n")
  let newLines = new.isEmpty ? [] : new.components(separatedBy: "\n")
  let shorter = min(oldLines.count, newLines.count)
  var head = 0
  var tail = 0

  while head < shorter, oldLines[head] == newLines[head] { head += 1 }

  while tail < shorter - head, oldLines[oldLines.count - 1 - tail] == newLines[newLines.count - 1 - tail] { tail += 1 }

  return oldLines[..<head].map { " " + $0 } + oldLines[head..<(oldLines.count - tail)].map { "-" + $0 } + newLines[head..<(newLines.count - tail)].map { "+" + $0 } + oldLines[(oldLines.count - tail)...].map { " " + $0 }
}

/// The CLI's suggested rule changes in plain words: "Always allow swift test in Theseus", "Allow all edits this session".
func suggestionLabel(_ suggestions: [PermissionUpdate], projectName: String) -> String? {
  guard !suggestions.isEmpty else { return nil }

  func scoped(_ what: String, _ destination: PermissionUpdate.Destination, verb: String = String(localized: .permissionSuggestionAllow)) -> String {
    switch destination {
    case .session: String(localized: .permissionSuggestionSession(verb: verb.capitalized, what: what))
    case .projectSettings, .localSettings: String(localized: .permissionSuggestionProject(verb: verb, what: what, project: projectName))
    case .userSettings: String(localized: .permissionSuggestionEveryProject(verb: verb, what: what))
    case .cliArg: String(localized: .permissionSuggestionCliArg(verb: verb.capitalized, what: what))
    }
  }

  let phrases = suggestions.map { suggestion in
    switch suggestion {
    case .addRules(let rules, let behavior, let destination):
      scoped(rules.map(ruleText).joined(separator: " and "), destination, verb: String(localized: behavior == .allow ? .permissionSuggestionAllow : behavior == .deny ? .permissionSuggestionDeny : .permissionSuggestionAskBefore))
    case .setMode(.acceptEdits, _):
      String(localized: .permissionSuggestionAllEdits)
    case .setMode(.bypassPermissions, _):
      String(localized: .permissionSuggestionSkipPrompts)
    case .setMode(let mode, _):
      String(localized: .permissionSuggestionSwitchMode(mode: mode.rawValue))
    case .addDirectories(let directories, let destination):
      scoped(String(localized: .permissionSuggestionAccess(folders: directories.map { URL(filePath: $0).lastPathComponent }.joined(separator: " and "))), destination)
    default:
      String(localized: .permissionSuggestionOther)
    }
  }

  return phrases[0] + phrases.dropFirst().map { " and " + $0.prefix(1).lowercased() + $0.dropFirst() }.joined()
}

/// A rule as the thing it allows: "swift test" for `Bash(swift test:*)`, "edits in Sources" for `Edit(/Sources/**)`.
private func ruleText(_ rule: PermissionRule) -> String {
  let content = rule.ruleContent ?? ""
  let folder = URL(filePath: content.replacing(/\/?\*+$/, with: "")).lastPathComponent

  switch rule.toolName {
  case "Bash":
    return content.isEmpty ? String(localized: .permissionRuleAllCommands) : content.replacing(/:\*$/, with: "")
  case "Edit", "Write", "MultiEdit", "NotebookEdit":
    return content.isEmpty ? String(localized: .permissionRuleAllEdits) : String(localized: .permissionRuleEditsIn(folder: folder))
  case "Read":
    return content.isEmpty ? String(localized: .permissionRuleReadingFiles) : String(localized: .permissionRuleReading(folder: folder))
  case "WebFetch":
    return content.isEmpty ? String(localized: .permissionRuleFetchingPages) : String(localized: .permissionRuleFetching(domain: content.replacing(/^domain:/, with: "")))
  default:
    return content.isEmpty ? toolDisplayName(rule.toolName) : "\(toolDisplayName(rule.toolName)) \(content)"
  }
}
