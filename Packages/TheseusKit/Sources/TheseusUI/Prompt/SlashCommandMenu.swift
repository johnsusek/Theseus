import AppKit
import TheseusCore

/// The prompt's `/` commands: a menu of the commands matching the draft's first word as it is typed, and a picked command's arguments
/// dimmed after the caret until the next edit or caret move.
@MainActor
final class SlashCommandMenu {
  let menu = SuggestionMenu(label: String(localized: .Components.promptCommands))
  let hint: NSTextField = HintLabel(labelWithString: "")
  private unowned let textView: NSTextView
  private let commands: () -> [SkillSnapshot.Command]
  private var state = SlashCompletion.Menu()
  /// The draft as the hint's pick left it.
  private var hinted = ""

  init(textView: NSTextView, commands: @escaping () -> [SkillSnapshot.Command]) {
    self.textView = textView
    self.commands = commands
    hint.font = PromptEditor.font
    hint.textColor = .placeholderTextColor
    hint.lineBreakMode = .byTruncatingTail
    hint.isHidden = true
    textView.addSubview(hint)
    menu.onPick = { [unowned self] row in pick(row) }
    menu.onClose = { [unowned self] in state.close() }
  }

  /// The draft changed. Only `typed` text opens the menu, not a draft the app set.
  func textChanged(typed: Bool) {
    hint.isHidden = true
    update(typed: typed)
  }

  /// The hint also ends here when the draft is no longer the one its pick left: undo, redo and text an input method is composing
  /// change the draft and move the caret without reporting a text change.
  func caretMoved() {
    if textView.string != hinted || textView.selectedRange() != NSRange(location: (hinted as NSString).length, length: 0) { hint.isHidden = true }

    update(typed: false)
  }

  private func update(typed: Bool) {
    guard !textView.hasMarkedText() else { return }

    state.update(text: textView.string, selection: textView.selectedRange(), typed: typed, commands: commands)
    show()
  }

  /// Hangs the listed commands by the slash, while the draft has the keyboard.
  private func show() {
    guard let window = textView.window, window.firstResponder === textView else { return close() }

    let slash = textView.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
    menu.show(state.rows.map { SuggestionMenu.Item(title: "/\($0.name)", subtitle: $0.description) }, at: slash, in: window)
  }

  func close() {
    state.close()
    menu.close()
  }

  /// The prompt moved or changed width.
  func reposition() {
    placeHint()

    if menu.isShown { show() }
  }

  /// The keys the open menu takes from the draft: the arrows move the highlight, Return and Tab pick, Esc closes.
  func perform(_ command: Selector) -> Bool {
    guard menu.isShown else { return false }

    switch command {
    case #selector(NSResponder.moveUp(_:)): menu.moveHighlight(by: -1)
    case #selector(NSResponder.moveDown(_:)): menu.moveHighlight(by: 1)
    case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): pick(menu.highlighted)
    case #selector(NSResponder.cancelOperation(_:)):
      state.dismiss()
      menu.close()
    default: return false
    }

    return true
  }

  /// Puts the command in place of what was typed of it, which closes the menu, and shows its arguments when the caret ends the draft.
  private func pick(_ row: Int) {
    guard state.rows.indices.contains(row), let typed = SlashCompletion.range(in: textView.string, caret: textView.selectedRange().location) else { return }

    let picked = state.rows[row]
    textView.insertText(picked.insertion, replacementRange: typed)
    guard !picked.hint.isEmpty, textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0) else { return }

    hinted = textView.string
    hint.stringValue = picked.hint
    hint.isHidden = false
    placeHint()
  }

  /// After the caret on the last line's baseline, as wide as the room left on that line.
  private func placeHint() {
    guard !hint.isHidden, let window = textView.window, let layout = textView.textLayoutManager, let content = layout.textContentManager else { return }
    guard let last = content.location(layout.documentRange.endLocation, offsetBy: -1), let fragment = layout.textLayoutFragment(for: last), let line = fragment.textLineFragments.last else { return }

    let caret = textView.convert(window.convertFromScreen(textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)), from: nil)
    let baseline = textView.textContainerOrigin.y + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
    let width = max(textView.bounds.width - textView.textContainerInset.width - caret.minX - 1, 0)
    hint.frame = NSRect(x: caret.minX + 1, y: baseline - hint.firstBaselineOffsetFromTop, width: width, height: hint.intrinsicContentSize.height)
  }
}

/// A label that a click passes through to the draft under it. A click on a plain label reaches the draft's `mouseDown` without making
/// the draft first responder.
private final class HintLabel: NSTextField {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
