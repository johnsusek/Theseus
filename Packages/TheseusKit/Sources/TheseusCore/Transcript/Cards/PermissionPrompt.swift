import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What a permission card says: a title, what the tool would do, and the words for its checkbox and buttons.
public struct PermissionPrompt: Equatable {
  /// What the tool would do, as the card shows it.
  public enum Body: Equatable {
    /// Patch lines, each starting with a space, `+` or `-`, colored as `language`.
    case diff([String], language: String? = nil)
    /// Monospaced text, such as a command or a file's new contents, colored as `language`.
    case code(String, language: String? = nil)
    /// A plan, as Markdown.
    case markdown(String)
    /// Plain text, such as the tool's own description of the call.
    case text(String)
  }

  /// The card's heading, such as "Edit main.swift?".
  public var title: String
  /// The SF Symbol name beside the title.
  public var symbol: String
  /// What the tool would do.
  public var body: Body
  /// The label for saving the CLI's suggested rules with the answer. Nil when it suggested none.
  public var checkbox: String?
  /// The button that allows the call.
  public var allowTitle = String(localized: .permissionAllow)
  /// The button that denies the call.
  public var denyTitle = String(localized: .permissionDeny)
  /// The card asks to approve a plan, for leaving plan mode.
  public var isPlan = false

  /// Reads what the card says from the call's tool and input. `fileExists` tells a Write that replaces a file from one that creates
  /// it, and `projectName` goes in the checkbox label for rules the CLI would save in the project.
  public init(toolName: String, displayName: String?, input: JSONValue, description: String?, suggestions: [PermissionUpdate], projectName: String, fileExists: Bool) {
    let kind = ToolKind(name: toolName, input: input)
    let file = toolPath(kind, input: input).map { URL(filePath: $0).lastPathComponent } ?? ""
    let language = codeLanguage(ofFile: file)
    checkbox = suggestionLabel(suggestions, projectName: projectName)

    switch kind {
    case .plan:
      title = String(localized: .permissionPlanTitle)
      symbol = "list.bullet.clipboard"
      body = .markdown(input["plan"]?.string ?? "")
      allowTitle = String(localized: .permissionPlanApprove)
      denyTitle = String(localized: .permissionPlanKeepPlanning)
      isPlan = true
      // Approving a plan sets the mode to continue in, so there are no suggested rules to save with it.
      checkbox = nil
    case .file(.edit):
      let edits = input["edits"]?.array ?? [input]
      title = String(localized: .permissionEditTitle(file: file))
      symbol = "pencil.line"
      body = .diff(edits.flatMap { editLines(old: $0["old_string"]?.string ?? "", new: $0["new_string"]?.string ?? $0["new_source"]?.string ?? "") }, language: language)
    case .file(.write):
      title = String(localized: fileExists ? .permissionWriteReplace(file: file) : .permissionWriteCreate(file: file))
      symbol = "doc.badge.plus"
      body = .code((input["content"]?.string ?? "").trimmingCharacters(in: .newlines), language: language)
    case .permissionMode:
      let mode = input["mode"]?.string.map(PermissionMode.init(rawValue:))
      title = String(localized: .permissionModeTitle(mode: mode.map(modeName) ?? String(localized: .permissionModeAnother)))
      symbol = "lock.shield"
      body = .text(input["reason"]?.string ?? "")
      allowTitle = String(localized: .permissionModeSwitch)
      // A saved rule would let the model change its own permissions without asking again.
      checkbox = nil
    case .shell:
      title = String(localized: .permissionBashTitle)
      symbol = "terminal"
      body = .code((input["command"]?.string ?? "").trimmingCharacters(in: .newlines), language: "bash")
    default:
      title = String(localized: .permissionToolTitle(tool: displayName ?? toolDisplayName(toolName)))
      symbol = "hand.raised"
      body = description.map { .text($0) } ?? .code(readableJSON(input), language: "json")
    }
  }
}

extension PermissionPrompt {
  /// Reads what the card says from a permission request, checking whether its `file_path` exists.
  public init(_ request: PermissionRequest, projectName: String) {
    let exists = request.input["file_path"]?.string.map { FileManager.default.fileExists(atPath: $0) } ?? false
    self.init(toolName: request.toolName, displayName: request.displayName, input: request.input, description: request.description, suggestions: request.suggestions, projectName: projectName, fileExists: exists)
  }
}

/// What Allow or Deny on a card sends back. `always` saves the rules the CLI suggested.
public func permissionDecision(for request: PermissionRequest, allow: Bool, always: Bool) -> PermissionDecision {
  if request.plan != nil { return allow ? .approvePlan() : .rejectPlan(feedback: "Keep planning. The user did not approve this plan.") }

  if allow { return .allow(updatedPermissions: always ? request.suggestions : []) }

  return .deny(message: "The user denied this request.")
}

/// An edit as patch lines: the lines both strings start and end with are context, the rest are removed and added.
public func editLines(old: String, new: String) -> [String] {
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
public func suggestionLabel(_ suggestions: [PermissionUpdate], projectName: String) -> String? {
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

  switch ToolKind(name: rule.toolName, input: [:]) {
  case .shell:
    return content.isEmpty ? String(localized: .permissionRuleAllCommands) : content.replacing(/:\*$/, with: "")
  case .file(.write), .file(.edit):
    return content.isEmpty ? String(localized: .permissionRuleAllEdits) : String(localized: .permissionRuleEditsIn(folder: folder))
  case .file(.read):
    return content.isEmpty ? String(localized: .permissionRuleReadingFiles) : String(localized: .permissionRuleReading(folder: folder))
  case .fetch:
    return content.isEmpty ? String(localized: .permissionRuleFetchingPages) : String(localized: .permissionRuleFetching(domain: content.replacing(/^domain:/, with: "")))
  default:
    return content.isEmpty ? toolDisplayName(rule.toolName) : "\(toolDisplayName(rule.toolName)) \(content)"
  }
}
