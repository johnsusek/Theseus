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
    let state = PermissionCardState()
    let card = PermissionCardView(prompt: prompt, body: TranscriptRenderer().permissionBody(prompt.body), bodyLimit: prompt.isPlan ? 420 : 220, layoutDelegate: layoutDelegate, state: state, isActive: true) { [unowned self] allow in
      answer(permissionDecision(for: request, allow: allow, always: state.always))
    }
    let size = NSSize(width: Self.width, height: card.height(for: Self.width))

    card.frame = NSRect(origin: .zero, size: size)
    view = card
    preferredContentSize = size
  }
}

/// A question form's picks and typed Other answers, which outlive the form, so a card rebuilt after scrolling away keeps them.
final class QuestionFormState {
  /// Each question's picked options by position, Other last.
  var picked: [Set<Int>] = []
  var typed: [String] = []
}

/// AskUserQuestion's questions, each with its options as radio buttons, or checkboxes when several can be picked.
/// Answer hands back every question's picks; Skip hands back nil. In the transcript Answer has no key equivalent, since Return belongs to the prompt field.
final class QuestionForm: NSStackView {
  private let questions: [UserQuestion]
  private var choices: [[NSButton]] = []
  /// Each question's last choice, Other, and the field its answer is typed in.
  private var others: [(button: NSButton, field: NSTextField)] = []
  /// Whether each question takes several picks.
  private var multiple: [Bool] = []
  private let send = NSButton(title: String(localized: .requestAnswer), target: nil, action: nil)
  private let decide: ([String: String]?) -> Void
  private let state: QuestionFormState
  /// Hands focus back when Esc leaves the form or it is answered while focused. Nil in the popover, where Esc closes the popover.
  var onLeave: (() -> Void)?
  /// Wrapping labels and how far each sits in from the form's padding.
  private var wrapping: [(label: NSTextField, indent: CGFloat)] = []

  /// The width the form's text wraps to.
  var width = RequestDetailController.width {
    didSet { for item in wrapping { item.label.preferredMaxLayoutWidth = width - 32 - item.indent } }
  }

  init(_ questions: [UserQuestion], answersOnReturn: Bool, state: QuestionFormState = QuestionFormState(), decide: @escaping ([String: String]?) -> Void) {
    self.questions = questions
    self.decide = decide
    self.state = state
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 14
    edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    translatesAutoresizingMaskIntoConstraints = false

    for question in questions { addArrangedSubview(section(question)) }

    for (buttons, picked) in zip(choices, state.picked) {
      for index in picked where buttons.indices.contains(index) { buttons[index].state = .on }
    }

    for (other, typed) in zip(others, state.typed) { other.field.stringValue = typed }

    let skip = NSButton(title: String(localized: .requestSkip), target: self, action: #selector(pressSkip))
    let row = NSStackView(views: [NSView(), skip, send])

    send.target = self
    send.action = #selector(pressAnswer)
    send.keyEquivalent = answersOnReturn ? "\r" : ""
    skip.toolTip = String(localized: .requestSkipTip)
    row.spacing = 8
    addArrangedSubview(row)
    row.widthAnchor.constraint(equalTo: widthAnchor, constant: -32).isActive = true
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("QuestionForm is built in code") }

  private func section(_ question: UserQuestion) -> NSView {
    let text = NSTextField(wrappingLabelWithString: question.question)
    let options = NSStackView()
    var buttons: [NSButton] = []

    text.font = .systemFont(ofSize: 13, weight: .semibold)
    text.isSelectable = true
    text.preferredMaxLayoutWidth = width - 32
    wrapping.append((text, 0))
    options.orientation = .vertical
    options.alignment = .leading
    options.spacing = 4

    for option in question.options {
      // Radio buttons that share a superview and an action act as one group.
      let button = question.multiSelect ? QuestionChoice(checkboxWithTitle: option.label, target: self, action: #selector(picked)) : QuestionChoice(radioButtonWithTitle: option.label, target: self, action: #selector(picked))
      button.form = self
      button.toolTip = option.description
      buttons.append(button)
      options.addArrangedSubview(button)

      guard let description = option.description, !description.isEmpty else { continue }

      // The description starts under the option's title, past the glyph.
      let indent = button.cell?.titleRect(forBounds: NSRect(origin: .zero, size: button.fittingSize)).minX ?? 22
      let detail = NSTextField(wrappingLabelWithString: description)
      detail.textColor = .secondaryLabelColor
      detail.font = .systemFont(ofSize: 12)
      detail.preferredMaxLayoutWidth = width - 32 - indent
      wrapping.append((detail, indent))
      options.addArrangedSubview(detail)
      options.setCustomSpacing(6, after: detail)
      detail.leadingAnchor.constraint(equalTo: options.leadingAnchor, constant: indent).isActive = true
    }

    // Other takes an answer in the user's own words, as the CLI's own question form does. Typing in its field picks it.
    let other = question.multiSelect ? QuestionChoice(checkboxWithTitle: String(localized: .requestOther), target: self, action: #selector(picked)) : QuestionChoice(radioButtonWithTitle: String(localized: .requestOther), target: self, action: #selector(picked))
    other.form = self
    let field = NSTextField(string: "")
    field.placeholderString = String(localized: .requestOtherPlaceholder)
    field.delegate = self
    field.setAccessibilityLabel(String(localized: .requestOtherLabel))
    field.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
    let otherRow = NSStackView(views: [other, field])
    otherRow.spacing = 6
    options.addArrangedSubview(otherRow)
    buttons.append(other)
    others.append((other, field))
    multiple.append(question.multiSelect)

    choices.append(buttons)

    let views = [question.header.map { header -> NSView in
      let label = NSTextField(labelWithString: header.uppercased())
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
      label.textColor = .secondaryLabelColor
      return label
    }, text, options].compactMap(\.self)
    let stack = NSStackView(views: views)

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    return stack
  }

  /// Each question's picked labels, several joined with ", " as the CLI expects. Nil while a single-pick question has no pick; a checkbox question may be left empty.
  private var answers: [String: String]? {
    var answers: [String: String] = [:]

    for ((question, buttons), other) in zip(zip(questions, choices), others) {
      let typed = other.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      // Other counts once something is typed in it.
      if other.button.state == .on, typed.isEmpty { return nil }

      let picked = buttons.filter { $0.state == .on }.map { $0 === other.button ? typed : $0.title }

      if picked.isEmpty, !question.multiSelect { return nil }

      answers[question.question] = picked.isEmpty ? "None of these" : picked.joined(separator: ", ")
    }

    return answers
  }

  private func update() {
    send.isEnabled = answers != nil
    state.picked = choices.map { buttons in Set(buttons.indices.filter { buttons[$0].state == .on }) }
    state.typed = others.map(\.field.stringValue)
  }

  /// Other's radio button sits in a row of its own, outside the options' automatic group, so one choice turns off the rest here.
  @objc private func picked(_ sender: NSButton) {
    if sender.state == .on, let index = choices.firstIndex(where: { $0.contains(sender) }), !multiple[index] {
      for button in choices[index] where button !== sender { button.state = .off }
    }

    if let other = others.first(where: { $0.button === sender }), sender.state == .on { window?.makeFirstResponder(other.field) }

    update()
  }

  /// Answers with what is picked, when every question has an answer. Returns whether it did.
  @discardableResult func submit() -> Bool {
    guard let answers else { return false }

    finish(answers)
    return true
  }

  func skip() {
    finish(nil)
  }

  private func finish(_ answers: [String: String]?) {
    let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
    decide(answers)

    if hadFocus { onLeave?() }
  }

  @objc private func pressAnswer() {
    submit()
  }

  @objc private func pressSkip() {
    skip()
  }

  /// Focuses the first picked option, else the first option. Returns false when there is none.
  @discardableResult func focus() -> Bool {
    let all = choices.flatMap(\.self)
    guard let button = all.first(where: { $0.state == .on }) ?? all.first else { return false }

    return window?.makeFirstResponder(button) ?? false
  }

  /// Moves focus by a number of options across every question, stopping at the ends.
  private func move(from button: NSButton, by step: Int) {
    let all = choices.flatMap(\.self)
    guard let index = all.firstIndex(of: button) else { return }

    window?.makeFirstResponder(all[min(max(index + step, 0), all.count - 1)])
  }

  /// Moves focus to the first option of the next or previous question, wrapping around.
  private func jump(from button: NSButton, by step: Int) {
    guard let question = choices.firstIndex(where: { $0.contains(button) }) else { return }

    let next = (question + step + choices.count) % choices.count
    window?.makeFirstResponder(choices[next].first)
  }

  /// Keys on a focused option: arrows move, Tab and Shift-Tab change question, Return answers, Esc leaves, 1 to 9 pick by position.
  /// Space is the button's own.
  fileprivate func handle(_ event: NSEvent, on button: NSButton) -> Bool {
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let question = choices.firstIndex(where: { $0.contains(button) }) else { return false }

    switch event.specialKey {
    case .upArrow?:
      move(from: button, by: -1)
      return true
    case .downArrow?:
      move(from: button, by: 1)
      return true
    case .tab?:
      jump(from: button, by: 1)
      return true
    case .backTab?:
      jump(from: button, by: -1)
      return true
    case .carriageReturn?, .enter?:
      if !submit() { NSSound.beep() }
      return true
    default:
      break
    }

    if event.keyCode == 53, let onLeave {
      onLeave()
      return true
    }

    guard let digit = Int(event.charactersIgnoringModifiers ?? ""), choices[question].indices.contains(digit - 1) else { return false }

    let target = choices[question][digit - 1]
    window?.makeFirstResponder(target)
    target.performClick(nil)
    return true
  }
}

/// An option that takes focus even with keyboard navigation off in System Settings, so the form works from the keyboard.
private final class QuestionChoice: NSButton {
  weak var form: QuestionForm?

  override var acceptsFirstResponder: Bool { true }
  override var canBecomeKeyView: Bool { true }

  override func keyDown(with event: NSEvent) {
    if form?.handle(event, on: self) == true { return }

    super.keyDown(with: event)
  }
}

extension QuestionForm: NSTextFieldDelegate {
  /// Typing an answer picks Other.
  func controlTextDidChange(_ note: Notification) {
    guard let field = note.object as? NSTextField, let other = others.first(where: { $0.field === field }) else { return }

    if !field.stringValue.isEmpty, other.button.state != .on {
      other.button.state = .on
      picked(other.button)
    } else {
      update()
    }
  }

  /// In Other's field: Up and Down move to the options around it, Tab changes question, Return answers, Esc leaves.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard let other = others.first(where: { $0.field === control }) else { return false }

    switch selector {
    case #selector(NSResponder.moveUp(_:)):
      move(from: other.button, by: -1)
    case #selector(NSResponder.moveDown(_:)):
      move(from: other.button, by: 1)
    case #selector(NSResponder.insertTab(_:)):
      jump(from: other.button, by: 1)
    case #selector(NSResponder.insertBacktab(_:)):
      jump(from: other.button, by: -1)
    case #selector(NSResponder.insertNewline(_:)):
      if !submit() { NSSound.beep() }
    case #selector(NSResponder.cancelOperation(_:)):
      guard let onLeave else { return false }

      onLeave()
    default:
      return false
    }

    return true
  }
}
