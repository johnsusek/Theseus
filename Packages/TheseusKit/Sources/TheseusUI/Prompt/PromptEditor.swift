import AppKit
import MarkdownEngine
import SwiftUI
import TheseusCore

/// The prompt's draft as Markdown with live styling. The engine keeps its text view private, so keys, paste, drops and Find reach the prompt
/// through the engine's hooks, and the text view itself is looked up in the hosted view tree.
package final class PromptEditor: NSView {
  @MainActor @Observable fileprivate final class Model {
    var text = ""
    var placeholder: NSAttributedString?
    var isEditable = true
    weak var findTarget: NSResponder?
    var completion: EditorCompletion?
  }

  private struct Editor: View {
    @Bindable var model: Model
    weak var host: PromptEditor?

    var body: some View {
      let drop = EditorFileDrop(action: { _, _ in .handOff }, markdown: { _ in nil }, handOff: { urls in host?.onDropFiles(urls) })

      NativeTextViewWrapper(text: $model.text, configuration: PromptEditor.configuration, fontName: PromptEditor.font.fontName, fontSize: PromptEditor.font.pointSize, documentId: "prompt", isEditable: model.isEditable, onPaste: { host?.onPaste($0) ?? false }, onCommand: { host?.onCommand($0) ?? false }, findTarget: model.findTarget, fileDrop: drop, placeholder: model.placeholder, completion: model.completion)
    }
  }

  package static let font = NSFont.systemFont(ofSize: 14)
  /// Space above and below the text, inside the scroll view.
  package static let inset = 5.0

  private static let configuration = {
    var configuration = MarkdownEditorConfiguration.theseus
    configuration.overscroll = OverscrollPolicy(percent: 0, maxPoints: 0, minPoints: 0)
    configuration.textInsets = TextInsets(horizontal: 0, vertical: inset)
    // Typed prose has parentheses of its own, and a closing one typed after an auto-closed pair doubles it.
    configuration.lists.autoClosePairsEnabled = false
    configuration.spellChecking = .init(continuousSpellChecking: true, grammarChecking: false, automaticSpellingCorrection: false, automaticQuoteSubstitution: NSSpellChecker.isAutomaticQuoteSubstitutionEnabled)
    return configuration
  }()

  private let model = Model()
  private var hosting: NSHostingView<Editor>!
  /// A key command about to run, such as `insertNewline(_:)`; true when the prompt took it.
  package var onCommand: (Selector) -> Bool = { _ in false }
  /// Paste or Paste and Match Style; true when the prompt took the pasteboard.
  package var onPaste: (NSPasteboard) -> Bool = { _ in false }
  package var onDropFiles: ([URL]) -> Void = { _ in }
  /// Every change to the text, typed or set.
  package var onChange: () -> Void = {}
  /// Takes Find in place of the draft.
  package var findTarget: NSResponder? {
    get { model.findTarget }
    set { model.findTarget = newValue }
  }

  package var placeholder: NSAttributedString? {
    get { model.placeholder }
    set { model.placeholder = newValue }
  }

  package var isEditable: Bool {
    get { model.isEditable }
    set { model.isEditable = newValue }
  }

  /// What a `/` at the start of the draft completes, read each time the list asks.
  package var commands: () -> [SkillSnapshot.Command] = { [] }

  /// Typing `/` first opens the completion list; a pick shows the command's arguments after the caret until the next edit.
  private func makeCompletion() -> EditorCompletion {
    EditorCompletion(triggers: ["/"], range: { text, caret in SlashCompletion.range(in: text, caret: caret) }, items: { [weak self] partial in
      guard let self else { return [] }

      return SlashCompletion.rows(for: partial, in: commands()).map { EditorCompletion.Item(label: $0.label, insertion: $0.insertion, hint: $0.hint) }
    })
  }

  /// The engine's text view, built on the first layout.
  package private(set) var textView: NSTextView?

  /// The text's height with its insets, which grows as it wraps.
  package var contentHeight: CGFloat {
    guard let layout = textView?.textLayoutManager else { return 0 }

    layout.ensureLayout(for: layout.documentRange)
    return layout.usageBoundsForTextContainer.height + Self.inset * 2
  }

  /// One line of text, with the editor's extra line spacing.
  private static let lineHeight = ceil(font.ascender - font.descender + font.leading) + 4
  private static let oneLineHeight = 30.0

  /// Grows from one line to eight with the text. Once the draft wraps, it keeps an empty line's room below it.
  override package var intrinsicContentSize: NSSize {
    var height = max(contentHeight, Self.oneLineHeight)

    if height > Self.oneLineHeight + 1 { height += Self.lineHeight }

    return NSSize(width: NSView.noIntrinsicMetric, height: ceil(min(height, Self.lineHeight * 8 + Self.inset * 2)))
  }

  /// The text rewraps at a new width, which changes the height it needs.
  override package func setFrameSize(_ newSize: NSSize) {
    let widthChanged = newSize.width != frame.width
    super.setFrameSize(newSize)

    if widthChanged { invalidateIntrinsicContentSize() }
  }

  package init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
    model.completion = makeCompletion()
    hosting = NSHostingView(rootView: Editor(model: model, host: self))
    hosting.sizingOptions = []
    hosting.safeAreaRegions = []
    hosting.frame = bounds
    addSubview(hosting)
    hosting.layoutSubtreeIfNeeded()
    findTextView()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptEditor is built in code") }

  override package func layout() {
    let resized = hosting.frame.size != bounds.size
    super.layout()
    hosting.frame = bounds
    hosting.layoutSubtreeIfNeeded()
    findTextView()

    if resized { revealCaret() }
  }

  /// While the text fits, the clip stays at the top, since a scroll made before the prompt grew would stay; once it does not, the caret's
  /// line shows.
  private func revealCaret() {
    guard let textView, let scrollView = textView.enclosingScrollView else { return }

    let clip = scrollView.contentView
    var top = 0.0

    if contentHeight > clip.bounds.height + 0.5, let window {
      let caret = clip.convert(window.convertFromScreen(textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)), from: nil)
      let bottom = (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height
      top = clip.bounds.minY

      if caret.maxY + Self.inset > clip.bounds.maxY { top = caret.maxY + Self.inset - clip.bounds.height }

      if caret.minY - Self.inset < clip.bounds.minY { top = caret.minY - Self.inset }

      top = min(max(top, 0), max(bottom, 0))
    }

    guard top != clip.bounds.minY else { return }

    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
    scrollView.reflectScrolledClipView(clip)
  }

  /// Replaces the text as one untracked edit, which the engine restyles like any other, and drops the draft's undo history.
  package func replace(_ range: NSRange, with text: String, caret: Int) {
    guard let textView, let storage = textView.textStorage else {
      model.text = (model.text as NSString).replacingCharacters(in: range, with: text)
      return
    }

    storage.replaceCharacters(in: range, with: text)
    textView.setSelectedRange(NSRange(location: min(caret, storage.length), length: 0))
    textView.didChangeText()
    textView.undoManager?.removeAllActions()
  }

  package var text: String { textView?.string ?? model.text }

  private func findTextView() {
    guard textView == nil else { return }

    var pending: [NSView] = [hosting]

    while !pending.isEmpty {
      let view = pending.removeFirst()

      if let found = view as? NSTextView {
        textView = found
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: NSText.didChangeNotification, object: found)
        return
      }

      pending.append(contentsOf: view.subviews)
    }
  }

  /// The engine reveals the caret during the edit, before its frame grows, and the prompt has no overscroll to make room, so the caret's
  /// new line shows once the edit has settled.
  @objc private func textChanged() {
    invalidateIntrinsicContentSize()
    onChange()
    DispatchQueue.main.async { [weak self] in self?.revealCaret() }
  }
}
