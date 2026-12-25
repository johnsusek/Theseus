import AppKit
import TheseusCore
import TheseusRenderer
import TheseusUI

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
  copyToPasteboard(text)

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
      // Moved left by the padding around its symbol, so the symbol lines up with the text above.
      button.frame.origin.x = -((button.frame.width - (button.image?.size.width ?? 0)) / 2).rounded(.down)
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

/// Over a prompt sent more than once from the same point, flush with its bubble's right edge: a pull-down titled with the place of the
/// version shown, "Version 2 of 3", whose items show the others.
final class VersionsMenuView: NSView, CardContent {
  private let versions: PromptVersions
  private let onVersion: (String) -> Void
  private let picker = NSPopUpButton(frame: .zero, pullsDown: true)

  /// Off while the session is busy, since another version shows only once the session's process is closed.
  var canStep = true {
    didSet { picker.isEnabled = canStep }
  }

  override var isFlipped: Bool { true }

  /// `onVersion` takes the uuid of the version to show.
  init(versions: PromptVersions, canStep: Bool, onVersion: @escaping (String) -> Void) {
    self.versions = versions
    self.onVersion = onVersion
    self.canStep = canStep
    super.init(frame: .zero)

    picker.controlSize = .small
    picker.isBordered = false
    picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    picker.addItem(withTitle: String(localized: .transcriptVersionLabel(index: versions.index + 1, count: versions.ids.count)))

    for index in versions.ids.indices {
      picker.addItem(withTitle: String(localized: .transcriptVersionItem(index: index + 1)))
      picker.lastItem?.state = index == versions.index ? .on : .off
      picker.lastItem?.tag = index
    }

    picker.target = self
    picker.action = #selector(pick(_:))
    picker.isEnabled = canStep
    picker.sizeToFit()
    addSubview(picker)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("VersionsMenuView is built in code") }

  func height(for width: CGFloat) -> CGFloat { picker.frame.height }

  override func layout() {
    super.layout()
    picker.frame.origin = NSPoint(x: bounds.width - picker.frame.width, y: 0)
  }

  @objc private func pick(_ sender: NSPopUpButton) {
    guard let index = sender.selectedItem?.tag, index != versions.index, versions.ids.indices.contains(index) else { return }

    onVersion(versions.ids[index])
  }
}

/// The buttons under the prompt bubble the pointer is on: Copy, Edit to send it again from the same point, Fork from Here to fork
/// after its turn, and the star that adds it to or removes it from the favorites.
final class PromptActionsView: NSView {
  let elementId: String
  private let text: String
  private let favorites: FavoritePrompts?
  private let onEdit: (() -> Void)?
  private let onFork: (() -> Void)?

  init(elementId: String, text: String, favorites: FavoritePrompts?, onEdit: (() -> Void)?, onFork: (() -> Void)?) {
    self.elementId = elementId
    self.text = text
    self.favorites = favorites
    self.onEdit = onEdit
    self.onFork = onFork
    super.init(frame: .zero)

    let buttons = [
      symbolButton("doc.on.doc", label: String(localized: .transcriptCopy), target: self, action: #selector(copyPrompt(_:))),
      onEdit.map { _ in symbolButton("pencil", label: String(localized: .transcriptEditPrompt), target: self, action: #selector(edit)) },
      onFork.map { _ in symbolButton("arrow.branch", label: String(localized: .transcriptForkFromHere), target: self, action: #selector(fork)) },
      favorites.map { _ in symbolButton("star", label: "", target: self, action: #selector(toggleFavorite)) },
    ].compactMap { $0 }

    for (index, button) in buttons.enumerated() {
      button.frame.origin = NSPoint(x: Double(index) * 26, y: 0)
      addSubview(button)
    }

    frame.size = NSSize(width: Double(buttons.count) * 26 - 4, height: 18)

    guard let favorites, let star = buttons.last else { return }

    keepCurrent(self) { [text, weak star] _ in
      guard let star else { return }

      let isFavorite = favorites.contains(text)
      let label = String(localized: isFavorite ? .favoritesRemove : .favoritesAdd)
      star.image = NSImage(systemSymbolName: isFavorite ? "star.fill" : "star", accessibilityDescription: label)
      star.toolTip = label
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptActionsView is built in code") }

  @objc private func copyPrompt(_ sender: NSButton) { copyShowingCheck(text, from: sender) }

  @objc private func edit() { onEdit?() }

  @objc private func fork() { onFork?() }

  /// The star follows the favorites, so a change from the context menu or another window shows on it too.
  @objc private func toggleFavorite() {
    do {
      try favorites?.toggle(text)
    } catch {
      showError(error, as: String(localized: .favoritesChangeFailed), on: window)
    }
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
