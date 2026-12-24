import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What a waiting session asks for, which decides the control that answers it.
public enum RequestKind {
  case permission, question, plan

  /// Reads the kind from the request's tool: questions and plans by name, anything else as a permission.
  public init(_ request: PermissionRequest) {
    switch ToolKind(name: request.toolName, input: request.input) {
    case .question: self = .question
    case .plan: self = .plan
    default: self = .permission
    }
  }
}

/// A question a sidebar row answers with a button per choice.
public struct RowQuestion: Equatable {
  /// The question.
  public let text: String
  /// The labels of the buttons, in order.
  public let choices: [String]
  /// The request a choice answers; nil for a `wrap_up` question, which a choice answers as the next prompt.
  public let requestId: String?
}

extension Session {
  /// The oldest request the running process waits on.
  public var request: PermissionRequest? { live?.isRunning == true ? live?.pendingPermissions.first : nil }

  /// A request of one pick-one question, else the last turn's `wrap_up` question once nothing runs. Nil while another process
  /// has the session open, since a reply here would not reach it.
  public var rowQuestion: RowQuestion? {
    guard agent == nil, owner == nil else { return nil }

    if let request {
      let questions = request.questions
      guard RequestKind(request) == .question, questions.count == 1, !questions[0].multiSelect else { return nil }

      return RowQuestion(text: questions[0].question, choices: questions[0].options.map(\.label), requestId: request.requestId)
    }

    guard activityState == .idle, lastTurnStatus != .running, let ask, let text = ask.ask else { return nil }

    return RowQuestion(text: text, choices: ask.actions, requestId: nil)
  }

  /// Answers a permission request a row listed, as its card's buttons would with the checkbox off. One answered meanwhile is left as it is.
  public func answerPermission(_ request: PermissionRequest, allow: Bool) {
    guard RequestKind(request) == .permission else { return }

    live?.respond(to: request, with: permissionDecision(for: request, allow: allow, always: false))
  }

  /// Answers the only question of a request a row listed with one of its options.
  public func answerQuestion(_ request: PermissionRequest, _ label: String) { answer(request, with: label) }

  /// Answers a request with typed text: one question takes it as the answer, a form of several takes it as the user's own words in
  /// place of picking, and a permission request is denied with it as the reason.
  public func answer(_ request: PermissionRequest, with text: String) {
    let questions = request.questions
    let decision: PermissionDecision = if RequestKind(request) == .permission {
      .deny(message: "The user denied this request and said: \(text)")
    } else if questions.count == 1 {
      .answer([questions[0].question: text], to: request)
    } else {
      .deny(message: ownWordsPrefix + text)
    }

    live?.respond(to: request, with: decision)
  }
}

/// A permission request in one line for a row, which offers Allow right beside it: a command names the command,
/// and anything else says what its card's title says.
public func requestSummary(_ request: PermissionRequest, projectName: String) -> String {
  let prompt = PermissionPrompt(request, projectName: projectName)
  guard ToolKind(name: request.toolName, input: request.input) == .shell, case .code(let command, _) = prompt.body, !command.isEmpty else { return prompt.title }

  let line = command.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? command
  let shown = line.count > 80 ? line.prefix(79) + "\u{2026}" : line + (command.contains("\n") ? " \u{2026}" : "")
  return String(localized: .sessionRunCommand(command: String(shown)))
}
