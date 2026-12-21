import AppKit
import MarkdownEngine
import TheseusCore

/// An editor for one file's draft: plain text with syntax colors, or Markdown with live styling.
@MainActor protocol ViewerEditorView: NSView {
  var onEdit: (String) -> Void { get set }
  var editingText: NSTextView? { get }
  /// The height of what covers the editor's top, such as a toolbar, which its text scrolls under.
  var topInset: CGFloat { get set }
  func reload(_ text: String)
}

extension ViewerSourceView: ViewerEditorView {
  var editingText: NSTextView? { textView }
  var topInset: CGFloat {
    get { contentInsets.top }
    set { setTopInset(newValue) }
  }
}

extension NSScrollView {
  /// Insets the content for what covers the top, keeping a document that showed its start showing it.
  func setTopInset(_ inset: CGFloat) {
    guard inset != contentInsets.top else { return }

    let showedStart = contentView.bounds.minY <= -contentInsets.top
    contentInsets.top = inset
    guard showedStart else { return }

    contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: -inset))
    reflectScrolledClipView(contentView)
  }
}

/// One file's draft and the editor that shows it. Other Viewers can share the draft, so the editor notes which of its changes it shows.
@MainActor final class ViewerFileEditor {
  let draft: ViewerFileDraft
  private(set) var view: any ViewerEditorView
  /// A Markdown file's other editor, styled or source, kept with its undo history while `view` shows.
  private var other: (any ViewerEditorView)?
  var shownRevision: Int
  var shownState = (dirty: false, conflict: false)

  init(draft: ViewerFileDraft, view: any ViewerEditorView) {
    self.draft = draft
    self.view = view
    shownRevision = draft.revision
  }

  /// Shows the other editor, made by `make` the first time, brought up to the draft's text.
  func swap(make: () -> any ViewerEditorView) {
    let next = other ?? make()

    next.reload(draft.text)
    other = view
    view = next
  }
}

/// Shows the selected file and keeps each open editor's draft, selection and undo history.
package final class ViewerFileView: NSView {
  private static let markdownExtensions: Set = ["md", "markdown", "mdown", "mkd"]
  /// The space between what covers the top and the start of the text, as in the transcript.
  private static let topGap = 16.0
  /// Posted with a shared draft as its object whenever a Viewer changes it.
  private static let sharedDraftChanged = Notification.Name("ViewerFileView.sharedDraftChanged")

  private var url: URL?
  package var onChange: (URL) -> Void = { _ in }
  package var onDraftChange: () -> Void = {}
  /// Called when a different view shows, such as the other Markdown editor or an editor for a file that appeared on disk.
  package var onDisplay: () -> Void = {}
  package var onOpenLink: (String, URL, Bool) -> Void = { _, _, _ in }
  package var menuItems: () -> [NSMenuItem] = { [] }
  /// Off, every file shows read-only, as files the user cannot write do.
  package var isEditable = true
  private let quickLook = ViewerQuickLookView()
  private lazy var readOnlySource = sourceView()
  private var editors: [String: ViewerFileEditor] = [:]
  private var shown: NSView?
  private let placeholder = ViewerPlaceholder()
  private lazy var conflict = conflictLabel()
  private var watch: DispatchSourceFileSystemObject?
  private var reloading: Task<Void, Never>?
  private var diffing: Task<Void, Never>?
  private var isMissing = false

  private var editor: ViewerFileEditor? { url.flatMap { editors[editorKey(for: $0)] } }
  package var focusView: NSView { (shown as? any ViewerEditorView)?.editingText ?? shown ?? self }
  package var isEditing: Bool { editor != nil }
  /// The file showing is an editable Markdown file, which can show as styled text or as its source.
  package var canShowSource: Bool { editor.map { Self.markdownExtensions.contains($0.draft.url.pathExtension.lowercased()) } == true }
  /// The text view of the editable Markdown file showing, styled or source, whose headings the jump bar lists.
  package var markdownTextView: NSTextView? { canShowSource ? editor?.view.editingText : nil }
  package var showsSource: Bool { canShowSource && editor?.view is ViewerSourceView }
  package var hasDirtyDrafts: Bool { editors.values.contains { $0.draft.isDirty } }
  package var dirtyDraftURLs: [URL] { editors.values.filter(\.draft.isDirty).map(\.draft.url) }

  private func editorKey(for url: URL) -> String { url.standardizedFileURL.path }

  private func removeEditor(at url: URL) { editors.removeValue(forKey: editorKey(for: url)) }

  package func dirtyDraftURL(at url: URL?) -> URL? {
    guard let url, let editor = editors[editorKey(for: url)], editor.draft.isDirty else { return nil }

    return editor.draft.url
  }

  package func discardCheck(at url: URL) -> ViewerFileDraft.DiscardCheck? {
    editors[editorKey(for: url)]?.draft.discardCheck
  }

  package func canDiscard(_ check: ViewerFileDraft.DiscardCheck, at url: URL) -> Bool {
    check.matches(editors[editorKey(for: url)]?.draft)
  }

  package override init(frame: NSRect) {
    super.init(frame: frame)
    NotificationCenter.default.addObserver(self, selector: #selector(sharedDraftChanged(_:)), name: Self.sharedDraftChanged, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerFileView is built in code") }

  private func draftChanged() {
    updateConflict()
    onDraftChange()
  }

  private func publish(_ draft: ViewerFileDraft) {
    NotificationCenter.default.post(name: Self.sharedDraftChanged, object: draft)
  }

  @objc private func sharedDraftChanged(_ notification: Notification) {
    guard let draft = notification.object as? ViewerFileDraft, let editor = editors[editorKey(for: draft.url)], editor.draft === draft else { return }

    if editor === self.editor, window != nil, !isHiddenOrHasHiddenAncestor { sync(editor) }

    let state = (dirty: draft.isDirty, conflict: draft.hasConflict)
    guard state != editor.shownState else { return }

    editor.shownState = state
    draftChanged()
  }

  /// Brings the editor's text up to the draft, which another Viewer may have changed while this one was not on screen.
  private func sync(_ editor: ViewerFileEditor) {
    guard editor.shownRevision != editor.draft.revision else { return }

    editor.view.reload(editor.draft.text)
    editor.shownRevision = editor.draft.revision
  }

  package override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window != nil, let editor { sync(editor) }
  }

  package func dirtyDraftURLs(at urls: some Sequence<URL>) -> [URL] {
    guard hasDirtyDrafts else { return [] }

    return urls.compactMap { dirtyDraftURL(at: $0) }
  }

  private func sourceView() -> ViewerSourceView {
    let source = ViewerSourceView()

    source.menuItems = { [weak self] in self?.menuItems() ?? [] }
    return source
  }

  private func conflictLabel() -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: String(localized: .Components.viewerFileDraftKept))

    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    field.textColor = .secondaryLabelColor
    field.isHidden = true
    addSubview(field)
    return field
  }

  private static func language(of url: URL) -> String? {
    switch url.lastPathComponent.lowercased() {
    case "makefile", "gnumakefile": "makefile"
    case "dockerfile", "containerfile": "dockerfile"
    default: codeLanguage(ofFile: url.path)
    }
  }

  /// Shows `url`, and follows it on disk. A file already showing stays as it is.
  package func show(_ url: URL) {
    guard url != self.url || isMissing != !FileManager.default.fileExists(atPath: url.path) else {
      if let editor { sync(editor) }

      return
    }

    reloading?.cancel()
    self.url = url
    readOnlySource.diffBase = nil
    let hasEditor = editor != nil
    isMissing = !FileManager.default.fileExists(atPath: url.path)
    present(url, keepingScroll: false)
    updateConflict()
    watchFile()
    if hasEditor { refresh(keepingScroll: false) }
  }

  package func reload(discardingDraft: Bool = false) {
    guard let url else { return }

    if discardingDraft {
      discardDraft(at: url)
      if let editor { sync(editor) }
    }

    refresh(keepingScroll: true)
  }

  /// Drops the file's unsaved edits in every Viewer that shares its draft.
  package func discardDraft(at url: URL) {
    guard let editor = editors[editorKey(for: url)], editor.draft.isDirty else { return }

    editor.draft.revert()
    publish(editor.draft)
  }

  private func openEditor(for draft: ViewerFileDraft) {
    let url = draft.url
    let editor = ViewerFileEditor(draft: draft, view: editorView(for: draft, source: !Self.markdownExtensions.contains(url.pathExtension.lowercased())))

    connect(editor.view, to: editor)

    editors[editorKey(for: url)] = editor

    display(editor.view)
    publish(draft)
  }

  private func editorView(for draft: ViewerFileDraft, source: Bool) -> any ViewerEditorView {
    let url = draft.url

    if !source {
      let markdown = ViewerMarkdownEditor(text: draft.text, documentId: url.path)
      markdown.menuItems = { [weak self] in self?.menuItems() ?? [] }
      markdown.onLink = { [weak self] target, external in self?.onOpenLink(target, url, external) }
      return markdown
    }

    let view = sourceView()
    view.textView.isEditable = true
    view.show(draft.text, language: Self.language(of: url), keepingScroll: false)
    return view
  }

  private func connect(_ view: any ViewerEditorView, to editor: ViewerFileEditor) {
    view.onEdit = { [weak self, weak editor] text in
      guard let self, let editor else { return }

      editor.draft.text = text
      editor.shownRevision = editor.draft.revision
      publish(editor.draft)
    }
  }

  /// Swaps an editable Markdown file between its styled text and its source. Both keep their own undo history.
  package func toggleSource() {
    guard canShowSource, let editor else { return }

    let hadFocus = window?.firstResponder === focusView
    let source = !showsSource

    editor.swap { [unowned self] in
      let view = editorView(for: editor.draft, source: source)
      connect(view, to: editor)
      return view
    }
    display(editor.view)

    if hadFocus { window?.makeFirstResponder(focusView) }
  }

  package func saveDraft(at url: URL) throws {
    guard let editor = editors[editorKey(for: url)], editor.draft.isDirty else { return }

    do {
      try editor.draft.save()
    } catch {
      if (error as? ViewerFileDraft.Failure) == .changedOnDisk {
        editor.draft.hasConflict = true
        publish(editor.draft)
      }

      throw error
    }

    editor.view.editingText?.breakUndoCoalescing()

    if editor === self.editor { watchFile() }

    onChange(editor.draft.url)
    publish(editor.draft)
  }

  /// Saves every Viewer's unsaved edits to the file at `url` or to files inside it, so a rename or move takes the edits with it.
  package static func saveDrafts(under url: URL) throws {
    for draft in ViewerFileDraft.dirtyDrafts(under: url) {
      do {
        try draft.save()
      } catch {
        if (error as? ViewerFileDraft.Failure) == .changedOnDisk { draft.hasConflict = true }

        NotificationCenter.default.post(name: sharedDraftChanged, object: draft)
        throw error
      }

      NotificationCenter.default.post(name: sharedDraftChanged, object: draft)
    }
  }

  package func closeDraft(at url: URL) {
    removeEditor(at: url)
    guard self.url.map(editorKey(for:)) == editorKey(for: url) else { return }

    self.url = nil
    stop()
    shown?.removeFromSuperview()
    shown = nil
  }

  /// Scrolls to `place` once the text view has its size: a line is selected and centered, a Markdown heading anchor is left to the
  /// engine, which puts the caret at its heading.
  package func reveal(_ place: FilePlace) {
    guard let textView = (shown as? any ViewerEditorView)?.editingText else { return }

    switch place {
    case .line(let line):
      reveal(line: line, in: textView)
    case .anchor(let anchor):
      DispatchQueue.main.async {
        if !textView.revealMarkdownAnchor(anchor) { NSSound.beep() }
      }
    }
  }

  private func reveal(line: Int, in textView: NSTextView) {
    DispatchQueue.main.async {
      let text = textView.string as NSString
      var range = NSRange(location: 0, length: 0)

      for _ in 0..<line {
        guard range.upperBound < text.length || range.upperBound == 0 else { break }

        range = text.lineRange(for: NSRange(location: range.upperBound, length: 0))
      }

      let content = text.substring(with: range).trimmingCharacters(in: .newlines) as NSString
      let selection = NSRange(location: range.location, length: content.length)
      textView.setSelectedRange(selection)
      textView.scrollRangeToVisible(selection)

      // `firstRect` answers in screen coordinates, so the line comes back into the text view's own to center it in the clip view.
      if let scroll = textView.enclosingScrollView, let window = textView.window {
        let screenRect = textView.firstRect(forCharacterRange: selection, actualRange: nil)
        let rect = textView.convert(window.convertFromScreen(screenRect), from: nil)
        let clip = scroll.contentView
        let top = min(max(rect.midY - clip.bounds.height / 2, -scroll.contentInsets.top), max(textView.frame.height - clip.bounds.height, 0))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
      }

      textView.showFindIndicator(for: selection)
    }
  }

  /// Reads a disk change into a clean draft. Local edits survive even if the path disappears.
  private func load(_ url: URL, keepingScroll: Bool) async {

    isMissing = !FileManager.default.fileExists(atPath: url.path)

    if let editor {
      do {
        try await editor.draft.refreshFromDisk()
        guard self.url == url, !Task.isCancelled else { return }

        sync(editor)

        if !editor.draft.isDirty, !editor.draft.isWritable { removeEditor(at: url) }
      } catch {
        guard self.url == url, !Task.isCancelled else { return }

        if editor.draft.isDirty { editor.draft.hasConflict = true } else { removeEditor(at: url) }
      }

      publish(editor.draft)
    }

    present(url, keepingScroll: keepingScroll)
    updateConflict()
  }

  private func present(_ url: URL, keepingScroll: Bool) {
    if let editor {
      sync(editor)
      return display(editor.view)
    }

    if isMissing {
      log.error("The Viewer's file \(url.path, privacy: .public) is gone")
      placeholder.show(symbol: "doc.questionmark", title: String(localized: .Components.viewerFileMissing), detail: url.path)
      return display(placeholder)
    }

    do {
      let draft = try ViewerFileDraft.shared(at: url)

      if isEditable, draft.isWritable { return openEditor(for: draft) }

      readOnlySource.show(draft.text, language: Self.language(of: url), keepingScroll: keepingScroll && shown === readOnlySource)
      display(readOnlySource)
    } catch ViewerFileDraft.Failure.unsupported {
      display(quickLook)
      quickLook.show(url)
    } catch {
      log.error("Could not read the Viewer's file \(url.path, privacy: .public): \(error)")
      placeholder.show(symbol: "doc.questionmark", title: String(localized: .Components.viewerFileUnreadable(path: url.path)), detail: error.localizedDescription)
      display(placeholder)
    }
  }

  /// Marks the shown source's lines against the file's last commit.
  private func markChanges(in source: ViewerSourceView, of url: URL) {
    diffing?.cancel()
    diffing = Task { [weak self] in
      let base = await committedText(of: url)
      guard !Task.isCancelled, self?.url == url else { return }

      source.diffBase = base
    }
  }

  private func display(_ view: NSView) {
    if let source = view as? ViewerSourceView, let url { markChanges(in: source, of: url) }

    guard shown !== view else { return }

    if shown === quickLook { quickLook.clear() }

    shown?.removeFromSuperview()
    shown = view
    addSubview(view, positioned: .below, relativeTo: conflict)
    needsLayout = true
    onDisplay()
  }

  private func updateConflict() {
    conflict.isHidden = editor?.draft.hasConflict != true || editor?.draft.isDirty != true
    needsLayout = true
  }

  /// An editor fills the view and its text scrolls under the toolbar, unless the conflict note sits below the toolbar. Quick Look draws
  /// to its edges, so it gets a margin; Markdown has its own. The view may still be zero-sized when a file first shows, where `insetBy`
  /// would give a null rect, so the margin is clamped.
  package override func layout() {
    super.layout()

    guard let shown else { return }
    var belowToolbar = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - safeAreaInsets.top, 0))

    if !conflict.isHidden {
      let labelWidth = max(bounds.width - 24, 0)
      let labelHeight = conflict.sizeThatFits(NSSize(width: labelWidth, height: CGFloat.greatestFiniteMagnitude)).height
      conflict.frame = NSRect(x: 12, y: belowToolbar.maxY - labelHeight - 6, width: labelWidth, height: labelHeight)
      belowToolbar.size.height = max(belowToolbar.height - labelHeight - 12, 0)
    }

    if var editor = shown as? any ViewerEditorView {
      let underToolbar = conflict.isHidden
      editor.frame = underToolbar ? bounds : belowToolbar
      editor.topInset = underToolbar ? safeAreaInsets.top + Self.topGap : 0
      return
    }

    let margin = shown === quickLook ? 16.0 : 0
    shown.frame = NSRect(x: margin, y: margin, width: max(belowToolbar.width - margin * 2, 0), height: max(belowToolbar.height - margin * 2, 0))
  }

  package func stop() {
    watch?.cancel()
    watch = nil
    reloading?.cancel()
    diffing?.cancel()
    quickLook.clear()
  }

  /// Watches the file's descriptor. A save that replaces the file, as many editors do, ends the watch, so every event starts a new one.
  private func watchFile() {
    watch?.cancel()
    watch = nil
    guard let url else { return }

    let fileDescriptor = open(url.path, O_EVTONLY | O_NONBLOCK)
    let isFolder = fileDescriptor < 0
    let descriptor = isFolder ? open(url.deletingLastPathComponent().path, O_EVTONLY) : fileDescriptor
    guard descriptor >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.url == url else { return }

        if !isFolder || FileManager.default.fileExists(atPath: url.path) { self.fileChanged() }
      }
    }
    source.setCancelHandler { Darwin.close(descriptor) }
    source.resume()
    watch = source
  }

  /// Waits for a burst of writes to settle before reading the file again.
  private func fileChanged() { refresh(keepingScroll: true, fromWatcher: true) }

  private func refresh(keepingScroll: Bool, fromWatcher: Bool = false) {
    reloading?.cancel()
    reloading = Task { [weak self] in
      if fromWatcher {
        do {
          try await Task.sleep(for: .milliseconds(150))
        } catch {
          return
        }
      }

      guard let self, !Task.isCancelled, let url else { return }

      watchFile()
      await load(url, keepingScroll: keepingScroll)
      guard !Task.isCancelled, self.url == url else { return }

      if fromWatcher { onChange(url) }
    }
  }
}
