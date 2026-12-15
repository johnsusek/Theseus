import AppKit
import ClaudeEngine

/// An AskUserQuestion request in the transcript: the questions with their options, then Skip and Answer.
final class QuestionCardView: RoundedFrame, CardContent {
  private let form: QuestionForm
  private let formWidth: NSLayoutConstraint
  private var formTop = NSLayoutConstraint()

  override var isFlipped: Bool { true }

  init(questions: [UserQuestion], state: QuestionFormState, leave: @escaping () -> Void, decide: @escaping ([String: String]?) -> Void) {
    form = QuestionForm(questions, answersOnReturn: false, state: state, decide: decide)
    form.onLeave = leave
    formWidth = form.widthAnchor.constraint(equalToConstant: form.width)
    super.init(corner: .card, tint: .controlAccentColor)
    addSubview(form)
    formTop = form.topAnchor.constraint(equalTo: topAnchor)
    NSLayoutConstraint.activate([formTop, form.leadingAnchor.constraint(equalTo: leadingAnchor), formWidth])
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .cardQuestion))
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

  /// The text puts the card at a line's fractional y. A button cell snaps its glyph to the pixel grid but not its title,
  /// so the form moves onto the grid to keep each glyph on its title's line.
  override func layout() {
    let offset = backingAlignedRect(bounds, options: .alignAllEdgesNearest).minY - bounds.minY

    if formTop.constant != offset { formTop.constant = offset }

    super.layout()
  }
}
