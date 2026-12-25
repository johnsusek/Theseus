import AppKit
import TheseusCore
import TheseusRenderer

/// What the pointer brings up over the transcript: the footer of its turn, the buttons under the prompt bubble it is on, and Copy
/// and Run on the code block it is on.
@MainActor
final class TranscriptHoverAccessories {
  /// The turn under the pointer, whose footer shows.
  private var hoveredTurn: Int?
  private unowned let textView: TranscriptTextView
  /// Where an element's text is in the text view.
  private let frame: (String) -> CGRect?
  /// The buttons under a prompt bubble, for the prompt's element and its text as sent.
  private let makePromptActions: (TranscriptElement, String) -> PromptActionsView
  /// The footers now made. Weak, since TextKit drops a footer's view with its element and when it scrolls far out of sight.
  private let footers = NSHashTable<TurnFooterView>.weakObjects()
  /// The buttons under the prompt bubble the pointer is on.
  private var promptActions: PromptActionsView?
  /// The buttons on the code block the pointer is on.
  private var codeButtons: CodeButtonsView?

  init(textView: TranscriptTextView, frame: @escaping (String) -> CGRect?, promptActions: @escaping (TranscriptElement, String) -> PromptActionsView) {
    self.textView = textView
    self.frame = frame
    makePromptActions = promptActions
  }

  /// A turn's footer, which shows while the pointer is over its turn.
  func footer(_ footer: TurnFooter, turn: Int) -> TurnFooterView {
    let view = TurnFooterView(footer: footer, turn: turn, isShown: turn == hoveredTurn)
    footers.add(view)
    return view
  }

  /// The pointer moved onto `element`, or off the text.
  func update(over element: TranscriptElement?) {
    let turn = element?.turn

    if turn != hoveredTurn {
      hoveredTurn = turn

      for footer in footers.allObjects { footer.animator().alphaValue = footer.turn == turn ? 1 : 0 }
    }

    updatePromptActions(for: element)
    updateCodeButtons()
  }

  /// Shows the buttons under a prompt bubble while the pointer is on the bubble or on the buttons, and hides them otherwise.
  func updatePromptActions(for element: TranscriptElement?) {
    if let element, element.id == promptActions?.elementId { return }

    let pointer = textView.window.map { textView.convert($0.mouseLocationOutsideOfEventStream, from: nil) }

    if let promptActions, let pointer, let bubble = frame(promptActions.elementId), bubble.union(promptActions.frame).insetBy(dx: -4, dy: -4).contains(pointer), element != nil {
      return
    }

    promptActions?.removeFromSuperview()
    promptActions = nil

    guard let element, case .prompt(let text, _, _, let source, _) = element.kind, let bubble = frame(element.id) else { return }

    let actions = makePromptActions(element, source ?? text)
    // The bubble pads its text by `bubbleInset` on the right and 12 points below; the buttons sit 4 points under it, flush with its right edge.
    actions.frame.origin = NSPoint(x: bubble.maxX + Decoration.bubbleInset - actions.frame.width, y: bubble.maxY + 16)

    // Send Now sits under the last queued prompt, where the buttons would cover it.
    if let sendNow = frame("sendNow"), sendNow.intersects(actions.frame) { return }

    textView.addSubview(actions)
    promptActions = actions
  }

  /// Shows Copy, and Run for a shell block, at the end of the first line of the code block under the pointer, and hides them otherwise.
  /// The buttons are kept while the pointer stays on the same block, and moved to where its first line is now.
  func updateCodeButtons() {
    let pointer = textView.window.map { textView.convert($0.mouseLocationOutsideOfEventStream, from: nil) }
    let place = pointer.flatMap { textView.visibleRect.contains($0) ? textView.paragraphOffset(at: $0) : nil }.flatMap(codeButtonsPlace)

    guard let place else {
      codeButtons?.removeFromSuperview()
      codeButtons = nil
      return
    }

    if codeButtons?.block != place.block {
      codeButtons?.removeFromSuperview()
      let buttons = CodeButtonsView(block: place.block)
      textView.addSubview(buttons)
      codeButtons = buttons
    }

    codeButtons?.frame.origin = place.origin
  }

  /// The code block whose line starts at `offset`, and where its buttons go: flush with its text's right edge, on its first line's baseline.
  private func codeButtonsPlace(_ offset: Int) -> (block: CodeBlockValue, origin: NSPoint)? {
    guard let storage = textView.textStorage, let content = textView.textContentStorage, let layout = textView.textLayoutManager, let width = textView.textContainer?.size.width, offset < storage.length else { return nil }
    guard let block = storage.attribute(.codeBlock, at: offset, effectiveRange: nil) as? CodeBlockValue else { return nil }

    let string = storage.string as NSString
    var start = offset

    func decoration(at offset: Int) -> Decoration? { (storage.attribute(.decoration, at: offset, effectiveRange: nil) as? DecorationValue)?.decoration }

    while start > 0, decoration(at: start)?.roundsTop != true { start = string.paragraphRange(for: NSRange(location: start - 1, length: 0)).location }

    guard let right = decoration(at: start)?.right, let location = content.location(content.documentRange.location, offsetBy: start) else { return nil }

    layout.ensureLayout(for: NSTextRange(location: location))
    guard let fragment = layout.textLayoutFragment(for: location), let line = fragment.textLineFragments.first else { return nil }

    // The buttons reach 3 points under the baseline, as an attachment of their height would.
    let baseline = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
    let origin = NSPoint(x: textView.textContainerOrigin.x + width - right - Decoration.codeInset - TranscriptStyle.codeButtonsWidth(language: block.language), y: textView.textContainerOrigin.y + baseline + 3 - 18)
    return (block, origin)
  }
}
