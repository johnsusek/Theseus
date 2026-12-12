import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A history row's answers, which its buttons send through the responder chain to the conversation.
@MainActor @objc protocol RowRequestActions {
  func allowRow(_ sender: NSControl)
  func denyRow(_ sender: NSControl)
  func answerRow(_ sender: NSPopUpButton)
  func reviewRow(_ sender: NSControl)
}

/// A label for a table cell: one line, truncated, in the system font.
@MainActor
func cellLabel(_ color: NSColor = .labelColor, truncation: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
  let label = NSTextField(labelWithString: "")
  label.textColor = color
  label.lineBreakMode = truncation
  label.translatesAutoresizingMaskIntoConstraints = false
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

/// A cell whose secondary label fills it, centered vertically.
final class TextCellView: NSTableCellView {
  init() {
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
}

/// The point size of every status dot: rows, tabs, the sidebar and the history.
let statusDotSize = 7.0

/// A session's status mark, or a group's symbol, in a fixed slot so titles beside it line up.
final class RowStatusMark: NSView {
  private let mark = NSImageView()
  private let dot = NSImage.SymbolConfiguration(pointSize: statusDotSize, weight: .regular)
  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    mark.translatesAutoresizingMaskIntoConstraints = false
    addSubview(mark)

    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 20),
      heightAnchor.constraint(equalToConstant: 16),
      mark.centerXAnchor.constraint(equalTo: centerXAnchor),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("RowStatusMark is built in code") }

  /// A session passes its mark; a group passes a symbol instead.
  func show(_ status: StatusMark?, symbol: String? = nil) {
    guard let status else {
      mark.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      mark.symbolConfiguration = nil
      mark.contentTintColor = .secondaryLabelColor
      mark.toolTip = nil
      return
    }

    mark.image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: status.title)
    mark.symbolConfiguration = status == .failed ? nil : dot
    mark.contentTintColor = status.color
    mark.toolTip = status.title
  }
}

/// How a status mark looks wherever it is drawn, in the sidebar's dot colors: orange while waiting, a red cross after a failure, gray
/// while running, blue while unread.
extension StatusMark {
  var symbol: String { self == .failed ? "xmark.circle.fill" : "circle.fill" }
  var color: NSColor {
    switch self {
    case .waiting: .systemOrange
    case .failed: .systemRed
    case .running: .systemGray
    case .unread: .systemBlue
    }
  }
}

/// The Name column: a session's status mark or a group's symbol, then the title.
final class NameCellView: NSTableCellView {
  private let mark = RowStatusMark()

  init() {
    super.init(frame: .zero)
    let label = cellLabel()

    textField = label
    addSubview(mark)
    addSubview(label)

    NSLayoutConstraint.activate([
      mark.leadingAnchor.constraint(equalTo: leadingAnchor),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NameCellView is built in code") }

  /// A session's row passes its mark; a group's passes its symbol.
  func show(title: String, status: StatusMark? = nil, symbol: String? = nil, isDimmed: Bool = false) {
    textField?.stringValue = title
    textField?.textColor = isDimmed ? .secondaryLabelColor : .labelColor
    toolTip = tooltipText(title)
    mark.show(status, symbol: symbol)
  }
}

/// An option of a row's pull-down, with the request it answers.
struct RowAnswer {
  let session: Session
  let request: PermissionRequest
  let label: String
}

/// The Activity column: what the session is doing, and the smallest control that answers its request.
/// Deny and Allow for a permission, a pull-down of the options for one question, Answer… for several, Review for a plan.
final class ActivityCellView: NSTableCellView {
  private let deny = NSButton(title: String(localized: .requestDeny), target: nil, action: #selector(RowRequestActions.denyRow(_:)))
  private let allow = NSButton(title: String(localized: .requestAllow), target: nil, action: #selector(RowRequestActions.allowRow(_:)))
  private let answer = NSPopUpButton(frame: .zero, pullsDown: true)
  private let review = NSButton(title: String(localized: .requestReview), target: nil, action: #selector(RowRequestActions.reviewRow(_:)))
  private let buttons = NSStackView()
  /// The request the controls answer. The pull-down's menu is rebuilt only for another request, so an open menu stays put.
  private(set) var listedRequest: PermissionRequest?

  init() {
    super.init(frame: .zero)
    let label = cellLabel(.secondaryLabelColor)

    for button in [deny, allow, review] {
      button.controlSize = .small
      button.bezelStyle = .push
    }

    deny.toolTip = String(localized: .requestDenyTip)
    allow.toolTip = String(localized: .requestAllowTip)
    answer.controlSize = .small
    answer.action = #selector(RowRequestActions.answerRow(_:))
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
  func show(_ text: String, request: PermissionRequest?, of session: Session? = nil) {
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
      item.representedObject = RowAnswer(session: session, request: request, label: option.label)
      return item
    }
    answer.toolTip = tooltipText(questions[0].question)
  }
}
