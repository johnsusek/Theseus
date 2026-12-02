import AppKit

/// A small borderless symbol button for the transcript's code blocks and turn footers.
@MainActor
private func symbolButton(_ symbol: String, label: String, target: AnyObject, action: Selector) -> NSButton {
  let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: target, action: action)
  button.isBordered = false
  button.contentTintColor = .secondaryLabelColor
  button.toolTip = label
  button.frame.size = NSSize(width: 22, height: 18)
  return button
}

/// Copies a button's text, and shows a checkmark on it for a moment.
@MainActor
private func copyShowingCheck(_ text: String, from button: NSButton) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(text, forType: .string)

  let image = button.image
  button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: String(localized: .transcriptCopied))

  Task { @MainActor in
    try? await Task.sleep(for: .seconds(1.5))
    button.image = image
  }
}

/// Copy, and Run for a shell block, at the end of a code block's first line. Run goes up the responder chain to the conversation.
final class CodeButtonsView: NSView {
  let code: String
  private static let shells: Set = ["bash", "sh", "zsh", "shell", "console"]
  private static var attachments: [String: (attachment: NSTextAttachment, width: CGFloat)] = [:]

  /// The buttons for a block, shared by every render of the same code so unchanged text compares equal.
  static func attachment(code: String, language: String?) -> (attachment: NSTextAttachment, width: CGFloat) {
    let key = (language ?? "") + "\n" + code

    if let made = attachments[key] { return made }

    if attachments.count > 500 { attachments = [:] }

    let isRunnable = shells.contains(language?.lowercased() ?? "")
    let size = NSSize(width: isRunnable ? 44 : 22, height: 18)
    let made: (attachment: NSTextAttachment, width: CGFloat) = (ViewAttachment(size: size) { CodeButtonsView(code: code, isRunnable: isRunnable) }, size.width)
    attachments[key] = made
    return made
  }

  private init(code: String, isRunnable: Bool) {
    self.code = code
    super.init(frame: NSRect(x: 0, y: 0, width: isRunnable ? 44 : 22, height: 18))

    let copyButton = symbolButton("doc.on.doc", label: String(localized: .transcriptCopy), target: self, action: #selector(copyCode(_:)))
    addSubview(copyButton)

    if isRunnable {
      let run = symbolButton("play", label: String(localized: .transcriptRunInTerminal), target: self, action: #selector(run(_:)))
      addSubview(run)
      copyButton.frame.origin.x = 22
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CodeButtonsView is built in code") }

  @objc private func copyCode(_ sender: NSButton) { copyShowingCheck(code, from: sender) }

  @objc private func run(_ sender: NSButton) { NSApp.sendAction(#selector(ConversationController.runInTerminal(_:)), to: nil, from: self) }
}

/// Under a finished turn: Copy for its replies, then its time and duration. It shows while the pointer is over its turn.
final class TurnFooterView: NSView, CardContent {
  let turn: Int
  private let replies: String

  override var isFlipped: Bool { true }

  init(footer: TurnFooter, turn: Int, isShown: Bool) {
    self.turn = turn
    replies = footer.replies
    super.init(frame: .zero)

    let label = NSTextField(labelWithString: footer.text)
    label.font = TranscriptStyle.calloutDigits
    label.textColor = .secondaryLabelColor
    label.isSelectable = true
    label.sizeToFit()

    var x = 0.0

    if !replies.isEmpty {
      let button = symbolButton("doc.on.doc", label: String(localized: .transcriptCopyReply), target: self, action: #selector(copyReplies(_:)))
      addSubview(button)
      x = button.frame.maxX + 6
    }

    label.frame.origin = NSPoint(x: x, y: 1)
    addSubview(label)
    alphaValue = isShown ? 1 : 0
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TurnFooterView is built in code") }

  func height(for width: CGFloat) -> CGFloat { 18 }

  @objc private func copyReplies(_ sender: NSButton) { copyShowingCheck(replies, from: sender) }
}

/// The buttons under the prompt bubble the pointer is on: Copy, Edit to send it again in a fork that ends before it, and Fork from Here to fork after its turn.
final class PromptActionsView: NSView {
  let elementId: String
  private let text: String
  private let onEdit: (() -> Void)?
  private let onFork: (() -> Void)?

  init(elementId: String, text: String, onEdit: (() -> Void)?, onFork: (() -> Void)?) {
    self.elementId = elementId
    self.text = text
    self.onEdit = onEdit
    self.onFork = onFork
    super.init(frame: .zero)

    let buttons = [
      symbolButton("doc.on.doc", label: String(localized: .transcriptCopy), target: self, action: #selector(copyPrompt(_:))),
      onEdit.map { _ in symbolButton("pencil", label: String(localized: .transcriptEditPrompt), target: self, action: #selector(edit)) },
      onFork.map { _ in symbolButton("arrow.triangle.branch", label: String(localized: .transcriptForkFromHere), target: self, action: #selector(fork)) },
    ].compactMap { $0 }

    for (index, button) in buttons.enumerated() {
      button.frame.origin = NSPoint(x: Double(index) * 26, y: 0)
      addSubview(button)
    }

    frame.size = NSSize(width: Double(buttons.count) * 26 - 4, height: 18)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptActionsView is built in code") }

  @objc private func copyPrompt(_ sender: NSButton) { copyShowingCheck(text, from: sender) }

  @objc private func edit() { onEdit?() }

  @objc private func fork() { onFork?() }
}

/// Under the prompts queued behind the running turn, flush with their bubbles' right edge: Send Now, which stops the turn so they run.
final class SendNowView: NSView, CardContent {
  private let onSend: () -> Void
  private lazy var button = NSButton(title: String(localized: .transcriptSendNow), target: self, action: #selector(send))

  override var isFlipped: Bool { true }

  init(onSend: @escaping () -> Void) {
    self.onSend = onSend
    super.init(frame: .zero)
    button.controlSize = .small
    button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    button.sizeToFit()
    addSubview(button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SendNowView is built in code") }

  func height(for width: CGFloat) -> CGFloat { button.frame.height }

  override func layout() {
    super.layout()
    button.frame.origin = NSPoint(x: bounds.width - button.frame.width, y: 0)
  }

  @objc private func send() { onSend() }
}
