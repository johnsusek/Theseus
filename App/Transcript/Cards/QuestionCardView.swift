import AppKit
import ClaudeEngine

/// An AskUserQuestion request in the transcript: the questions with their options, then Skip and Answer.
final class QuestionCardView: CardView, CardContent {
  private let form: QuestionForm
  private let formWidth: NSLayoutConstraint

  init(questions: [UserQuestion], state: RequestCardState, leave: @escaping () -> Void, decide: @escaping ([String: String]?) -> Void) {
    form = QuestionForm(questions, answersOnReturn: false, state: state, decide: decide)
    form.onLeave = leave
    formWidth = form.widthAnchor.constraint(equalToConstant: form.width)
    super.init(label: String(localized: .cardQuestion), tint: .controlAccentColor)
    addSubview(form)
    NSLayoutConstraint.activate([form.topAnchor.constraint(equalTo: topAnchor), form.leadingAnchor.constraint(equalTo: leadingAnchor), formWidth])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("QuestionCardView is built in code") }

  /// Conversation > Answer and Skip Question.
  @discardableResult func submit() -> Bool { form.submit() }

  func skip() { form.skip() }

  @discardableResult func focus() -> Bool { form.focus() }

  func height(for width: CGFloat) -> CGFloat {
    if form.width != width {
      form.width = width
      formWidth.constant = width
    }

    return form.fittingSize.height
  }
}
