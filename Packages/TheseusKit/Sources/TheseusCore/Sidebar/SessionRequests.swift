import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What a waiting session asks for, which decides the control that answers it.
public enum RequestKind {
  case permission, question, plan

  public init(_ request: PermissionRequest) {
    switch request.toolName {
    case "AskUserQuestion": self = .question
    case "ExitPlanMode": self = .plan
    default: self = .permission
    }
  }
}

extension Session {
  /// The oldest request the running process waits on.
  public var request: PermissionRequest? { live?.isRunning == true ? live?.pendingPermissions.first : nil }

  /// Answers a permission request a row listed, as its card's buttons would with the checkbox off. One answered meanwhile is left as it is.
  public func answerPermission(_ request: PermissionRequest, allow: Bool) {
    guard RequestKind(request) == .permission else { return }

    live?.respond(to: request, with: permissionDecision(for: request, allow: allow, always: false))
  }

  /// Answers the only question of a request a row listed with one of its options.
  public func answerQuestion(_ request: PermissionRequest, _ label: String) {
    guard let question = request.questions.first else { return }

    live?.respond(to: request, with: .answer([question.question: label], to: request))
  }
}

/// A permission request in one line for a row, which offers Allow right beside it: a command names the command,
/// and anything else says what its card's title says.
public func requestSummary(_ request: PermissionRequest, projectName: String) -> String {
  let prompt = PermissionPrompt(request, projectName: projectName)
  guard request.toolName == "Bash", case .code(let command, _) = prompt.body, !command.isEmpty else { return prompt.title }

  let line = command.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? command
  let shown = line.count > 80 ? line.prefix(79) + "\u{2026}" : line + (command.contains("\n") ? " \u{2026}" : "")
  return String(localized: .sessionRunCommand(command: String(shown)))
}
