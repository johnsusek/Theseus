import AppKit
import Quartz
import TheseusCore
import TheseusRenderer
import TheseusStorage

/// The transcript's text. A click on a tool sentence opens or closes it, a right-click offers Copy for what is under it,
/// and Copy leaves out the characters that stand in for attached views.
package final class TranscriptTextView: NSTextView {
  var onToggle: (String) -> Void = { _ in }
  var needsMoreHistory: () -> Bool = { false }
  var loadWholeDocument: () async -> Bool = { true }
  /// Wraps each change to the frame, which NSTextView ends by scrolling to keep its old viewport in view.
  var aroundResize: (() -> Void) -> Void = { $0() }
  private var documentAction: Task<Void, Never>?

  package override func setFrameSize(_ newSize: NSSize) { aroundResize { super.setFrameSize(newSize) } }

  private enum DocumentAction {
    case find, selectAll, moveToStart, selectToStart, scrollToStart, moveToEnd, selectToEnd, scrollToEnd
  }

  package override func performTextFinderAction(_ sender: Any?) { perform(.find, sender) }

  package override func selectAll(_ sender: Any?) { perform(.selectAll, sender) }

  package override func moveToBeginningOfDocument(_ sender: Any?) { perform(.moveToStart, sender) }

  package override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { perform(.selectToStart, sender) }

  package override func scrollToBeginningOfDocument(_ sender: Any?) { perform(.scrollToStart, sender) }

  package override func moveToEndOfDocument(_ sender: Any?) { perform(.moveToEnd, sender) }

  package override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { perform(.selectToEnd, sender) }

  package override func scrollToEndOfDocument(_ sender: Any?) { perform(.scrollToEnd, sender) }

  func cancelDocumentAction() {
    documentAction?.cancel()
    documentAction = nil
  }

  private func perform(_ action: DocumentAction, _ sender: Any?) {
    cancelDocumentAction()
    guard needsMoreHistory() else { return run(action, sender) }

    // A Find menu item may change tags before history finishes loading.
    let findItem = (sender as? NSMenuItem).map { item in
      let copy = NSMenuItem()
      copy.tag = item.tag
      return copy
    }
    documentAction = Task { [weak self] in
      guard let self, await loadWholeDocument(), !Task.isCancelled else { return }

      documentAction = nil
      run(action, findItem ?? sender)
    }
  }

  private func run(_ action: DocumentAction, _ sender: Any?) {
    switch action {
    case .find: super.performTextFinderAction(sender)
    case .selectAll: super.selectAll(sender)
    case .moveToStart: super.moveToBeginningOfDocument(sender)
    case .selectToStart: super.moveToBeginningOfDocumentAndModifySelection(sender)
    case .scrollToStart: super.scrollToBeginningOfDocument(sender)
    case .moveToEnd: super.moveToEndOfDocument(sender)
    case .selectToEnd: super.moveToEndOfDocumentAndModifySelection(sender)
    case .scrollToEnd: super.scrollToEndOfDocument(sender)
    }
  }

  /// The items for a right-click at a character offset. Empty gets the standard text menu.
  var contextItems: (Int) -> [NSMenuItem] = { _ in [] }
  /// The menu of a link right-clicked, empty for a link with none.
  var linkItems: (Any) -> [NSMenuItem] = { _ in [] }
  /// The file a link points at, nil for a web link.
  var fileOfLink: (Any) -> URL? = { _ in nil }
  /// The character offset of the paragraph under the pointer, or nil once it leaves the text.
  var onHover: (Int?) -> Void = { _ in }
  /// The images a click chose, which the Quick Look panel steps through.
  private var previewItems: [any QLPreviewItem] = []
  private lazy var panelControl = {
    let quickLook = QuickLook()
    quickLook.items = { [unowned self] in previewItems }
    return quickLook
  }()

  /// The tracking loop inside `super` returns at mouse up. A click that neither moved nor selected anything is a toggle,
  /// so dragging across a tool sentence still selects it.
  package override func mouseDown(with event: NSEvent) {
    let start = convert(event.locationInWindow, from: nil)
    let isPlain = event.clickCount == 1 && event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty
    let toggle = isPlain ? toggleId(at: start) : nil

    if event.clickCount == 1, let link = attributes(at: start)?[.link], let file = fileOfLink(link), FileManager.default.fileExists(atPath: file.path) {
      return trackProxy(file, link: link, event: event)
    }

    super.mouseDown(with: event)
    guard let toggle, let window, selectedRange().length == 0 else { return }

    let end = convert(window.mouseLocationOutsideOfEventStream, from: nil)

    if hypot(end.x - start.x, end.y - start.y) < 3 { onToggle(toggle) }
  }

  /// A link to an existing file or folder acts as its proxy, as a window's title icon does: a drag carries the file and a
  /// Command-click shows the folders that hold it, unless `linksOpenExternally` gives Command-click to the Viewer. A click without a
  /// drag opens the link as usual.
  private func trackProxy(_ file: URL, link: Any, event: NSEvent) {
    let opensExternally = AppSettings.shared.read(.linksOpenExternally) ?? false

    if event.modifierFlags.contains(.command), !opensExternally { return showPath(of: file, at: convert(event.locationInWindow, from: nil)) }

    guard let window else { return }

    while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
      if next.type == .leftMouseUp { return clicked(onLink: link, at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))) }

      guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) > 3 else { continue }

      let point = convert(next.locationInWindow, from: nil)
      let item = NSDraggingItem(pasteboardWriter: file as NSURL)
      item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: NSWorkspace.shared.icon(forFile: file.path))
      beginDraggingSession(with: [item], event: event, source: self)
      return
    }
  }

  private func showPath(of file: URL, at point: NSPoint) {
    let menu = NSMenu()
    // A project made by name alone never shows where its folder is.
    guard canReveal(file) else { return }

    let chain = Array(sequence(first: file) { $0.path == "/" ? nil : $0.deletingLastPathComponent() })

    for (index, folder) in chain.enumerated() {
      let item = NSMenuItem(title: FileManager.default.displayName(atPath: folder.path), action: #selector(revealPathItem(_:)), keyEquivalent: "")
      let icon = NSWorkspace.shared.icon(forFile: folder.path)
      icon.size = NSSize(width: 16, height: 16)
      item.image = icon
      item.target = self
      // Choosing a folder opens it in Finder with the item below it selected, as in a title bar's path menu.
      item.representedObject = chain[max(index - 1, 0)]
      menu.addItem(item)
    }

    menu.popUp(positioning: menu.items.first, at: point, in: self)
  }

  @objc private func revealPathItem(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private lazy var pointerArea = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self)

  package override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if !trackingAreas.contains(pointerArea) { addTrackingArea(pointerArea) }
  }

  /// The I-beam shows only over selectable text, and never over a tool sentence, since a click there toggles it.
  package override func resetCursorRects() {}

  package override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

  package override func mouseExited(with event: NSEvent) { onHover(nil) }

  package override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    onHover(paragraphOffset(at: point))
    let hit = superview.flatMap { hitTest(convert(point, to: $0)) }
    var isText = false

    if hit === self, attributes(at: point)?[.link] != nil {
      return NSCursor.pointingHand.set()
    } else if hit === self {
      isText = toggleId(at: point) == nil && attributes(at: point).map { $0[.attachment] == nil } == true
    } else if let field = hit as? NSTextField {
      isText = field.isSelectable
    } else if let view = hit as? NSTextView {
      isText = view.isSelectable
    }

    (isText ? NSCursor.iBeam : NSCursor.arrow).set()
  }

  /// Cards and code blocks' buttons are views inside the text, which the text's accessibility element leaves out, so they join its children.
  package override func accessibilityChildren() -> [Any]? {
    func cards(in view: NSView) -> [NSView] { view.subviews.flatMap { $0 is any CardContent || $0 is CodeButtonsView ? [$0] : cards(in: $0) } }

    return (super.accessibilityChildren() ?? []) + NSAccessibility.unignoredChildren(from: cards(in: self))
  }

  /// A tool sentence on screen opens and closes with a click, so VoiceOver and other assistive apps get an action for each.
  package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    guard let storage = textStorage, let content = textContentStorage, let viewport = textLayoutManager?.textViewportLayoutController.viewportRange else { return super.accessibilityCustomActions() }

    let start = content.offset(from: content.documentRange.location, to: viewport.location)
    let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
    var actions: [NSAccessibilityCustomAction] = []

    storage.enumerateAttribute(.toggle, in: NSRange(location: start, length: max(end - start, 0))) { value, range, _ in
      guard let id = value as? String else { return }

      let sentence = (storage.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
      let name = String(localized: .transcriptToggleSentence(sentence: String(sentence.prefix(80))))
      // Each action holds its own id, since two sentences can read the same.
      actions.append(NSAccessibilityCustomAction(name: name) { [weak self] in
        self?.onToggle(id)
        return self != nil
      })
    }

    return (super.accessibilityCustomActions() ?? []) + actions
  }

  /// Return or Enter opens or closes the tool sentence the selection is in, as a click on it would.
  package override func keyDown(with event: NSEvent) {
    let isReturn = event.keyCode == 36 || event.keyCode == 76
    let location = selectedRange().location

    if isReturn, event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty, let storage = textStorage, location < storage.length, let id = storage.attribute(.toggle, at: location, effectiveRange: nil) as? String {
      return onToggle(id)
    }

    super.keyDown(with: event)
  }

  package override func menu(for event: NSEvent) -> NSMenu? {
    let point = convert(event.locationInWindow, from: nil)

    // A right-click inside the selection acts on the selection.
    if selectedRange().length > 0, NSLocationInRange(characterIndexForInsertion(at: point), selectedRange()) { return super.menu(for: event) }

    guard let offset = paragraphOffset(at: point) else { return super.menu(for: event) }

    let link = attributes(at: point)?[.link].map(linkItems) ?? []
    let items = link.isEmpty ? contextItems(offset) : link
    guard !items.isEmpty else { return super.menu(for: event) }

    let menu = NSMenu()
    menu.items = items
    return menu
  }

  /// Plain and rich text only: RTFD would carry the attachments' placeholder files.
  package override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.rtf, .string] }

  /// Copy and drags go through here rather than the one-type variant, so both types are written here, from the cleaned selection.
  package override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
    let text = copiedSelection()
    pboard.declareTypes(types.filter { $0 == .rtf || $0 == .string }, owner: nil)

    if types.contains(.rtf), let rtf = text.rtf(from: NSRange(location: 0, length: text.length)) { pboard.setData(rtf, forType: .rtf) }

    return pboard.setString(text.string, forType: .string)
  }

  package override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    writeSelection(to: pboard, types: [type])
  }

  /// The selection without the characters that stand in for views, and with line separators as newlines.
  func copiedSelection() -> NSAttributedString {
    let text = NSMutableAttributedString()
    let storage = attributedString()

    for (index, range) in selectedRanges.map(\.rangeValue).enumerated() where range.length > 0 {
      if index > 0, text.length > 0 { text.append(NSAttributedString(string: "\n")) }

      text.append(storage.attributedSubstring(from: range))
    }

    text.removeAttribute(.attachment, range: NSRange(location: 0, length: text.length))

    // A `<details>` summary's link only opens its block in this view, so the rich text leaves the link out.
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      if (value as? URL)?.scheme == toggleScheme { text.removeAttribute(.link, range: range) }
    }

    // A table row reads as its cells, each whole, rather than as its wrapped lines.
    text.enumerateAttribute(.copyText, in: NSRange(location: 0, length: text.length), options: .reverse) { value, range, _ in
      guard let value = value as? String, let copy = value.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false).last else { return }

      let line = (text.string as NSString).substring(with: range).hasSuffix("\n") ? NSRange(location: range.location, length: range.length - 1) : range
      text.replaceCharacters(in: line, with: String(copy))
    }

    // A tool row's thumbnails follow a tab to the column's right edge, which goes with them.
    for (target, replacement) in [("\t\u{FFFC}", ""), ("\u{FFFC}", ""), ("\u{2028}", "\n")] {
      text.mutableString.replaceOccurrences(of: target, with: replacement, options: [], range: NSRange(location: 0, length: text.length))
    }

    return text
  }

  private func fragment(at point: NSPoint) -> (fragment: NSTextLayoutFragment, local: CGPoint)? {
    let inContainer = CGPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    guard let fragment = textLayoutManager?.textLayoutFragment(for: inContainer) else { return nil }

    return (fragment, CGPoint(x: inContainer.x - fragment.layoutFragmentFrame.minX, y: inContainer.y - fragment.layoutFragmentFrame.minY))
  }

  /// The toggle id of the paragraph whose text is under `point`.
  func toggleId(at point: NSPoint) -> String? {
    guard let hit = fragment(at: point), hit.fragment.textLineFragments.contains(where: { $0.typographicBounds.contains(hit.local) }) else { return nil }
    guard let text = (hit.fragment.textElement as? NSTextParagraph)?.attributedString, text.length > 0 else { return nil }

    return text.attribute(.toggle, at: 0, effectiveRange: nil) as? String
  }

  /// The attributes of the character under `point`, when it is over a line's glyphs rather than its margins or an empty line.
  private func attributes(at point: NSPoint) -> [NSAttributedString.Key: Any]? {
    guard let hit = fragment(at: point), let line = hit.fragment.textLineFragments.first(where: { $0.typographicBounds.contains(hit.local) }) else { return nil }

    let index = line.characterIndex(for: CGPoint(x: hit.local.x - line.typographicBounds.minX, y: hit.local.y - line.typographicBounds.minY))
    guard index >= 0, index < line.attributedString.length else { return nil }

    return line.attributedString.attributes(at: index, effectiveRange: nil)
  }

  /// The character offset where the paragraph at `point` starts.
  func paragraphOffset(at point: NSPoint) -> Int? {
    guard let content = textContentStorage, let hit = fragment(at: point) else { return nil }

    return content.offset(from: content.documentRange.location, to: hit.fragment.rangeInElement.location)
  }
}

/// The Quick Look panel takes its items from the first responder that accepts it.
extension TranscriptTextView {
  package func quickLook(_ items: [any QLPreviewItem], at index: Int) {
    previewItems = items
    panelControl.show(at: index, from: self)
  }

  // Quick Look calls these on the main thread, though AppKit leaves them nonisolated.
  package override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  package override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  package override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panelControl.end(panel)
      previewItems = []
    }
  }
}
