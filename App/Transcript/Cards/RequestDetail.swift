import AppKit
import ClaudeEngine
import TheseusCore
import TheseusRenderer

/// A request in full, in the popover on its row: the transcript's permission card for a permission or a plan, a form for questions.
/// None of its controls answers on Esc, which only closes the popover.
final class RequestDetailController: NSViewController {
  static let width = 480.0
  let request: PermissionRequest
  private let projectName: String
  private let answer: (PermissionDecision) -> Void
  private let layoutDelegate = TranscriptLayoutDelegate()

  init(request: PermissionRequest, projectName: String, answer: @escaping (PermissionDecision) -> Void) {
    self.request = request
    self.projectName = projectName
    self.answer = answer
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("RequestDetailController is built in code") }

  override func loadView() {
    if RequestKind(request) == .question {
      let form = QuestionForm(request.questions, answersOnReturn: true) { [unowned self] answers in
        answer(answers.map { .answer($0, to: request) } ?? .deny(message: "The user declined to answer."))
      }
      form.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
      view = form
      preferredContentSize = form.fittingSize
      return
    }

    let prompt = PermissionPrompt(request, projectName: projectName)
    let state = RequestCardState()
    let card = PermissionCardView(prompt: prompt, body: TranscriptRenderer.permissionBody(prompt.body), bodyLimit: prompt.isPlan ? 420 : 220, layoutDelegate: layoutDelegate, state: state) { [unowned self] allow in
      answer(permissionDecision(for: request, allow: allow, always: state.always))
    }
    let size = NSSize(width: Self.width, height: card.height(for: Self.width))

    card.frame = NSRect(origin: .zero, size: size)
    view = card
    preferredContentSize = size
  }
}
