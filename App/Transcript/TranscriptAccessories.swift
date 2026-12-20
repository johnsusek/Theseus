import AppKit
import TheseusCore
import TheseusRenderer

/// A small borderless symbol button for the transcript's code blocks and turn footers.
@MainActor
private func symbolButton(_ symbol: String, label: String, target: AnyObject, action: Selector) -> NSButton {
  let button = SymbolButton(symbol: symbol, label: label, target: target, action: action)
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
    do {
      try await Task.sleep(for: .seconds(1.5))
    } catch {
      return
    }

    button.image = image
  }
}

/// Copy, and Run for a shell block, over the end of a code block's first line while the pointer is on the block. Run goes up the responder chain to the conversation.
final class CodeButtonsView: NSView {
  let block: CodeBlockValue

  init(block: CodeBlockValue) {
    self.block = block
    super.init(frame: NSRect(x: 0, y: 0, width: TranscriptStyle.codeButtonsWidth(language: block.language), height: 18))

    let copyButton = symbolButton("doc.on.doc", label: String(localized: .transcriptCopy), target: self, action: #selector(copyCode(_:)))
    addSubview(copyButton)

    if TranscriptStyle.isShell(block.language) {
      let run = symbolButton("play", label: String(localized: .transcriptRunInTerminal), target: self, action: #selector(run(_:)))
      addSubview(run)
      copyButton.frame.origin.x = 22
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CodeButtonsView is built in code") }

  @objc private func copyCode(_ sender: NSButton) { copyShowingCheck(block.code, from: sender) }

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

/// The buttons under the prompt bubble the pointer is on: Copy, Edit to send it again from the same point, and Fork from Here to fork
/// after its turn. A prompt sent more than once has its place among its versions ahead of them, with a button to step each way.
final class PromptActionsView: NSView {
  let elementId: String
  private let text: String
  private let versions: (ids: [String], index: Int)?
  private let onVersion: ((String) -> Void)?
  private let onEdit: (() -> Void)?
  private let onFork: (() -> Void)?

  /// `onVersion` takes the uuid of the version to show; nil leaves the step buttons off.
  init(elementId: String, text: String, versions: (ids: [String], index: Int)?, onVersion: ((String) -> Void)?, onEdit: (() -> Void)?, onFork: (() -> Void)?) {
    self.elementId = elementId
    self.text = text
    self.versions = versions
    self.onVersion = onVersion
    self.onEdit = onEdit
    self.onFork = onFork
    super.init(frame: .zero)

    var x = 0.0

    if let versions {
      let earlier = symbolButton("chevron.left", label: String(localized: .transcriptPreviousVersion), target: self, action: #selector(showEarlier))
      let later = symbolButton("chevron.right", label: String(localized: .transcriptNextVersion), target: self, action: #selector(showLater))
      let place = NSTextField(labelWithString: String(localized: .transcriptVersionPlace(index: versions.index + 1, count: versions.ids.count)))

      place.font = TranscriptStyle.calloutDigits
      place.textColor = .secondaryLabelColor
      place.setAccessibilityLabel(String(localized: .transcriptVersionLabel(index: versions.index + 1, count: versions.ids.count)))
      place.sizeToFit()
      earlier.isEnabled = onVersion != nil && versions.index > 0
      later.isEnabled = onVersion != nil && versions.index < versions.ids.count - 1
      place.frame.origin = NSPoint(x: earlier.frame.maxX + 2, y: 1)
      later.frame.origin = NSPoint(x: place.frame.maxX + 2, y: 0)

      for view in [earlier, place, later] { addSubview(view) }

      x = later.frame.maxX + 10
    }

    let buttons = [
      symbolButton("doc.on.doc", label: String(localized: .transcriptCopy), target: self, action: #selector(copyPrompt(_:))),
      onEdit.map { _ in symbolButton("pencil", label: String(localized: .transcriptEditPrompt), target: self, action: #selector(edit)) },
      onFork.map { _ in symbolButton("arrow.triangle.branch", label: String(localized: .transcriptForkFromHere), target: self, action: #selector(fork)) },
    ].compactMap { $0 }

    for (index, button) in buttons.enumerated() {
      button.frame.origin = NSPoint(x: x + Double(index) * 26, y: 0)
      addSubview(button)
    }

    frame.size = NSSize(width: x + Double(buttons.count) * 26 - 4, height: 18)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptActionsView is built in code") }

  @objc private func copyPrompt(_ sender: NSButton) { copyShowingCheck(text, from: sender) }

  @objc private func edit() { onEdit?() }

  @objc private func fork() { onFork?() }

  @objc private func showEarlier() { step(-1) }

  @objc private func showLater() { step(1) }

  private func step(_ offset: Int) {
    guard let versions, versions.ids.indices.contains(versions.index + offset) else { return }

    onVersion?(versions.ids[versions.index + offset])
  }
}

/// Under the prompts queued behind the running turn, flush with their bubbles' right edge: Edit, which takes them back into the draft,
/// and Send Now, which stops the turn so they run.
final class SendNowView: NSView, CardContent {
  private let onSend: () -> Void
  private let onEdit: () -> Void
  private lazy var button = NSButton(title: String(localized: .transcriptSendNow), target: self, action: #selector(send))
  private lazy var editButton = symbolButton("pencil", label: String(localized: .transcriptEditPrompt), target: self, action: #selector(edit))

  override var isFlipped: Bool { true }

  init(onSend: @escaping () -> Void, onEdit: @escaping () -> Void) {
    self.onSend = onSend
    self.onEdit = onEdit
    super.init(frame: .zero)
    button.controlSize = .small
    button.isBordered = false
    button.contentTintColor = .controlAccentColor
    button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    button.sizeToFit()
    addSubview(editButton)
    addSubview(button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SendNowView is built in code") }

  func height(for width: CGFloat) -> CGFloat { max(button.frame.height, editButton.frame.height) }

  override func layout() {
    super.layout()
    button.frame.origin = NSPoint(x: bounds.width - button.frame.width, y: 0)
    editButton.frame.origin = NSPoint(x: button.frame.minX - editButton.frame.width - 6, y: (button.frame.height - editButton.frame.height) / 2)
  }

  @objc private func send() { onSend() }

  @objc private func edit() { onEdit() }
}
