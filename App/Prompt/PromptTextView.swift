import AppKit
import TheseusCore
import TheseusUI

/// The draft. Return submits; Shift-Return and Option-Return insert a newline.
final class PromptTextView: NSTextView {
  var onSubmit: () -> Void = {}
  /// Find searches the transcript, not the draft.
  weak var finder: NSTextView?
  var onAttach: ([PromptAttachment]) -> Void = { _ in }

  var placeholder = "" {
    didSet {
      setAccessibilityPlaceholderValue(suggestion ?? placeholder)
      needsDisplay = true
    }
  }
  /// The CLI's guess at the next prompt, drawn in place of the placeholder. Tab in an empty draft takes it.
  var suggestion: String? {
    didSet {
      setAccessibilityPlaceholderValue(suggestion ?? placeholder)
      needsDisplay = true
    }
  }

  /// Tab in an empty draft moves into a question Claude asked. Returns whether it did.
  var onTabOut: () -> Bool = { false }

  override func insertTab(_ sender: Any?) {
    if textStorage?.length == 0, onTabOut() { return }

    guard let suggestion, textStorage?.length == 0 else { return super.insertTab(sender) }

    insertText(suggestion, replacementRange: selectedRange())
  }

  /// Option-Return arrives as `insertNewlineIgnoringFieldEditor`, which the text view already handles.
  override func insertNewline(_ sender: Any?) {
    if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return super.insertNewline(sender) }

    onSubmit()
  }

  override func performTextFinderAction(_ sender: Any?) {
    finder?.performTextFinderAction(sender)
  }

  override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard menuItem.action == #selector(performTextFinderAction(_:)) else { return super.validateMenuItem(menuItem) }

    return finder?.validateMenuItem(menuItem) ?? false
  }

  /// Copied files, a copied image with no text, or long text become attachments, from Paste and Paste and Match Style alike.
  override func paste(_ sender: Any?) {
    attachPasteboard { super.paste(sender) }
  }

  override func pasteAsPlainText(_ sender: Any?) {
    attachPasteboard { super.pasteAsPlainText(sender) }
  }

  private func attachPasteboard(otherwise insert: () -> Void) {
    let attachments = PromptAttachment.read(from: .general, textWins: true)
    guard !attachments.isEmpty else { return insert() }

    onAttach(attachments)
  }

  /// Dropped files and images become attachments rather than text at the caret.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    PromptAttachment.canRead(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    PromptAttachment.canRead(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
  }

  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    PromptAttachment.canRead(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let attachments = PromptAttachment.read(from: sender.draggingPasteboard, textWins: false)
    guard !attachments.isEmpty else { return super.performDragOperation(sender) }

    onAttach(attachments)
    return true
  }

  override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
    if let sender, PromptAttachment.canRead(sender.draggingPasteboard) { return }

    super.concludeDragOperation(sender)
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard textStorage?.length == 0, let font else { return }

    // The placeholder fills the first line between whatever the line wraps around.
    let first = (textContainer?.exclusionPaths ?? []).map(\.bounds).filter { $0.minY == 0 }
    let padding = textContainer?.lineFragmentPadding ?? 0
    let start = first.filter { $0.minX == 0 }.map(\.maxX).max() ?? 0
    let end = first.filter { $0.minX > 0 }.map(\.minX).min() ?? bounds.width
    let rect = NSRect(x: textContainerOrigin.x + start + padding, y: textContainerOrigin.y, width: max(end - start - padding * 2, 0), height: font.ascender - font.descender + font.leading)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    (suggestion ?? placeholder).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor, .paragraphStyle: style])
  }
}
