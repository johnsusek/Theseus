import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A history row's answers, which its buttons send through the responder chain to the conversation.
@MainActor @objc package protocol RowRequestActions {
  func allowRow(_ sender: NSControl)
  func denyRow(_ sender: NSControl)
  func reviewRow(_ sender: NSControl)
}

/// A row's pick for its question, which a pull-down holds as a `RowAnswer` and sends up the responder chain to the app.
@MainActor @objc package protocol RowAnswerActions {
  func answerRow(_ sender: NSControl)
}

/// A pick for a row's question: an option of the request `requestId` names, or the reply to a `wrap_up` question while that is nil.
package struct RowAnswer {
  package let session: Session
  package let requestId: String?
  package let choice: String

  package init(session: Session, requestId: String?, choice: String) {
    self.session = session
    self.requestId = requestId
    self.choice = choice
  }
}

/// A cell whose secondary label fills it, centered vertically.
package final class TextCellView: NSTableCellView {
  package init() {
    super.init(frame: .zero)
    let label = cellLabel(.secondaryLabelColor)

    textField = label
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TextCellView is built in code") }

  package func show(_ text: String, tip: String? = nil) {
    textField?.stringValue = text
    textField?.toolTip = tip
  }
}

/// The Name column: a session's status mark or a group's symbol, centered in a fixed slot so the titles line up, then the title,
/// and a pin at the column's end for a pinned session.
package final class NameCellView: NSTableCellView {
  private let mark = MarkView()
  private let pin = MarkView(Mark(symbol: "pin.fill", tint: .tertiaryLabelColor, size: 10, label: String(localized: SidebarSection.pinnedTitle)))

  package init() {
    super.init(frame: .zero)
    let label = cellLabel()
    let title = NSStackView(views: [label, pin])

    textField = label
    mark.translatesAutoresizingMaskIntoConstraints = false
    title.spacing = 4
    title.translatesAutoresizingMaskIntoConstraints = false
    addSubview(mark)
    addSubview(title)

    NSLayoutConstraint.activate([
      mark.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
      title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      title.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NameCellView is built in code") }

  /// A session's row passes its status mark; a group's passes its symbol as a mark.
  package func show(title: String, mark: Mark? = nil, isDimmed: Bool = false, isPinned: Bool = false) {
    textField?.stringValue = title
    textField?.textColor = isDimmed ? .secondaryLabelColor : .labelColor
    toolTip = tooltipText(title)
    self.mark.show(mark)
    pin.isHidden = !isPinned
  }
}

/// The Activity column: what the session is doing, and the smallest control that answers its request.
/// Deny and Allow for a permission, a pull-down of the options for one question, Answer… for several, Review for a plan.
package final class ActivityCellView: NSTableCellView {
  private let deny = NSButton(title: String(localized: .requestDeny), target: nil, action: #selector(RowRequestActions.denyRow(_:)))
  private let allow = NSButton(title: String(localized: .requestAllow), target: nil, action: #selector(RowRequestActions.allowRow(_:)))
  private let answer = NSPopUpButton(frame: .zero, pullsDown: true)
  private let review = NSButton(title: String(localized: .requestReview), target: nil, action: #selector(RowRequestActions.reviewRow(_:)))
  private let buttons = NSStackView()
  /// The request the controls answer. The pull-down's menu is rebuilt only for another request, so an open menu stays put.
  package private(set) var listedRequest: PermissionRequest?

  package init() {
    super.init(frame: .zero)
    let label = cellLabel(.secondaryLabelColor)

    for button in [deny, allow, review] {
      button.controlSize = .small
      button.bezelStyle = .push
    }

    deny.toolTip = String(localized: .requestDenyTip)
    allow.toolTip = String(localized: .requestAllowTip)
    answer.controlSize = .small
    answer.action = #selector(RowAnswerActions.answerRow(_:))
    answer.addItem(withTitle: String(localized: .requestAnswer))
    buttons.orientation = .horizontal
    buttons.spacing = 4
    buttons.setViews([deny, allow, answer, review], in: .trailing)
    buttons.translatesAutoresizingMaskIntoConstraints = false
    buttons.setContentCompressionResistancePriority(.required, for: .horizontal)
    textField = label
    addSubview(label)
    addSubview(buttons)

    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      buttons.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
      buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      buttons.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivityCellView is built in code") }

  /// `request` is the session's oldest open request, which the cell offers to answer.
  package func show(_ text: String, request: PermissionRequest?, of session: Session? = nil) {
    let kind = request.map(RequestKind.init)
    let questions = request?.questions ?? []
    let picksOne = questions.count == 1 && !questions[0].multiSelect

    textField?.stringValue = text
    textField?.textColor = request == nil ? .secondaryLabelColor : .labelColor
    textField?.toolTip = tooltipText(text)
    deny.isHidden = kind != .permission
    allow.isHidden = kind != .permission
    answer.isHidden = kind != .question || !picksOne
    review.isHidden = kind != .plan && (kind != .question || picksOne)
    review.title = String(localized: kind == .plan ? .requestReview : .requestAnswerMore)
    review.toolTip = String(localized: kind == .plan ? .requestReviewPlanTip : .requestAnswerQuestionsTip)

    guard request?.requestId != listedRequest?.requestId else { return }

    listedRequest = request
    guard picksOne, kind == .question, let request, let session else { return }

    // The pull-down shows its first item as its title; the rest are the options.
    answer.menu?.items = [NSMenuItem(title: String(localized: .requestAnswer), action: nil, keyEquivalent: "")] + questions[0].options.map { option in
      let item = NSMenuItem(title: option.label, action: nil, keyEquivalent: "")
      item.toolTip = option.description
      // The item names its session and request, since the rows can reload while the menu is open.
      item.representedObject = RowAnswer(session: session, requestId: request.requestId, choice: option.label)
      return item
    }
    answer.toolTip = tooltipText(questions[0].question)
  }
}
