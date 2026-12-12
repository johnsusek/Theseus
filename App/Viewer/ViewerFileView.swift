import AppKit
import TheseusCore
import TheseusRenderer

/// An editor for one file's draft: plain text with syntax colors, or Markdown with live styling.
@MainActor protocol ViewerEditorView: NSView {
  var onEdit: (String) -> Void { get set }
  var editingText: NSTextView? { get }
  func reload(_ text: String)
}

extension ViewerSourceView: ViewerEditorView {
  var editingText: NSTextView? { textView }
}

/// Shows the selected file and keeps each open editor's draft, selection and undo history.
final class ViewerFileView: NSView {
  private static let markdownExtensions: Set = ["md", "markdown", "mdown", "mkd"]

  private final class Editor {
    let draft: ViewerFileDraft
    let view: any ViewerEditorView
    var hasConflict = false

    init(draft: ViewerFileDraft, view: any ViewerEditorView) {
      self.draft = draft
      self.view = view
    }
  }

  private var url: URL?
  var onChange: (URL) -> Void = { _ in }
  var onDraftChange: () -> Void = {}
  var onOpenLink: (String, URL, Bool) -> Void = { _, _, _ in }
  var menuItems: () -> [NSMenuItem] = { [] }
  private let quickLook = ViewerQuickLookView()
  private lazy var readOnlySource = sourceView()
  private var editors: [String: Editor] = [:]
  private var shown: NSView?
  private let placeholder = ViewerPlaceholder()
  private lazy var conflict = conflictLabel()
  private var watch: DispatchSourceFileSystemObject?
  private var reloading: Task<Void, Never>?
  private var diffing: Task<Void, Never>?
  private var isMissing = false

  private var editor: Editor? { url.flatMap { editors[$0.path] } }
  var focusView: NSView { (shown as? any ViewerEditorView)?.editingText ?? shown ?? self }
  var isEditing: Bool { editor != nil }
  var dirtyDraftURLs: [URL] { editors.values.filter(\.draft.isDirty).map(\.draft.url) }

  private func sourceView() -> ViewerSourceView {
    let source = ViewerSourceView()

    source.menuItems = { [weak self] in self?.menuItems() ?? [] }
    return source
  }

  private func conflictLabel() -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: String(localized: .viewerFileDraftKept))

    field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    field.textColor = .secondaryLabelColor
    field.isHidden = true
    addSubview(field)
    return field
  }

  private static func language(of url: URL) -> String? {
    let language: String?

    switch url.lastPathComponent.lowercased() {
    case "makefile", "gnumakefile": language = "makefile"
    case "dockerfile", "containerfile": language = "dockerfile"
    default: language = codeLanguage(ofFile: url.path)
    }

    guard let language, CodeHighlighter.knows(language) else { return nil }
    return language
  }

  /// Shows `url`, and follows it on disk. A file already showing stays as it is.
  func show(_ url: URL) {
    guard url != self.url || isMissing != !FileManager.default.fileExists(atPath: url.path) else { return }

    reloading?.cancel()
    self.url = url
    readOnlySource.diffBase = nil
    load(keepingScroll: false)
    watchFile()
  }

  func reload(discardingDraft: Bool = false) {
    guard let url else { return }

    if discardingDraft { editors.removeValue(forKey: url.path) }

    load(keepingScroll: true)
    watchFile()

    if discardingDraft { onDraftChange() }
  }

  private func openEditor(for draft: ViewerFileDraft) {
    let url = draft.url
    let view: any ViewerEditorView

    if Self.markdownExtensions.contains(url.pathExtension.lowercased()) {
      let markdown = ViewerMarkdownEditor(text: draft.text, documentId: url.path)
      markdown.menuItems = { [weak self] in self?.menuItems() ?? [] }
      markdown.onLink = { [weak self] target, external in self?.onOpenLink(target, url, external) }
      view = markdown
    } else {
      let source = sourceView()
      source.textView.isEditable = true
      source.show(draft.text, language: Self.language(of: url), keepingScroll: false)
      view = source
    }

    let editor = Editor(draft: draft, view: view)

    view.onEdit = { [weak self, weak editor] text in
      guard let self, let editor else { return }

      let wasDirty = editor.draft.isDirty
      editor.draft.text = text

      if editor.draft.isDirty != wasDirty {
        updateConflict()
        onDraftChange()
      }
    }
    editors[url.path] = editor
    display(view)
  }

  func saveDraft(at url: URL) throws {
    guard let editor = editors[url.path], editor.draft.isDirty else { return }

    do {
      try editor.draft.save()
    } catch {
      if (error as? ViewerFileDraft.Failure) == .changedOnDisk {
        editor.hasConflict = true
        updateConflict()
      }

      throw error
    }

    editor.hasConflict = false
    editor.view.editingText?.breakUndoCoalescing()

    if editor === self.editor { watchFile() }

    updateConflict()
    onChange(url)
    onDraftChange()
  }

  func closeDraft(at url: URL) {
    editors.removeValue(forKey: url.path)
    guard self.url?.path == url.path else { return }

    self.url = nil
    stop()
    shown?.removeFromSuperview()
    shown = nil
  }

  /// Selects line `line` of the shown text and scrolls it to the middle, once the text view has its size.
  func reveal(line: Int) {
    guard let textView = (shown as? any ViewerEditorView)?.editingText else { return }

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
        let top = min(max(rect.midY - clip.bounds.height / 2, 0), max(textView.frame.height - clip.bounds.height, 0))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
      }

      textView.showFindIndicator(for: selection)
    }
  }

  /// Reads a disk change into a clean draft. Local edits survive even if the path disappears.
  private func load(keepingScroll: Bool) {
    guard let url else { return }

    isMissing = !FileManager.default.fileExists(atPath: url.path)

    if let editor {
      do {
        if try editor.draft.refreshFromDisk() { editor.view.reload(editor.draft.text) }

        editor.hasConflict = false

        if !editor.draft.isDirty, !editor.draft.isWritable { editors.removeValue(forKey: url.path) }
      } catch {
        if editor.draft.isDirty { editor.hasConflict = true } else { editors.removeValue(forKey: url.path) }
      }
    }

    present(url, keepingScroll: keepingScroll)
    updateConflict()
  }

  private func present(_ url: URL, keepingScroll: Bool) {
    if let editor { return display(editor.view) }

    if isMissing {
      log.error("The Viewer's file \(url.path, privacy: .public) is gone")
      placeholder.show(symbol: "doc.questionmark", title: String(localized: .viewerFileMissing), detail: url.path)
      return display(placeholder)
    }

    do {
      let draft = try ViewerFileDraft(contentsOf: url)

      if draft.isWritable { return openEditor(for: draft) }

      readOnlySource.show(draft.text, language: Self.language(of: url), keepingScroll: keepingScroll && shown === readOnlySource)
      display(readOnlySource)
    } catch ViewerFileDraft.Failure.unsupported {
      display(quickLook)
      quickLook.show(url)
    } catch {
      log.error("Could not read the Viewer's file \(url.path, privacy: .public): \(error)")
      placeholder.show(symbol: "doc.questionmark", title: String(localized: .viewerFileUnreadable(path: url.path)), detail: error.localizedDescription)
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
  }

  private func updateConflict() {
    conflict.isHidden = editor?.hasConflict != true || editor?.draft.isDirty != true
    needsLayout = true
  }

  /// Quick Look draws to its edges, so it gets a margin; Markdown has its own. The view may still be zero-sized when a file first shows,
  /// where `insetBy` would give a null rect, so the margin is clamped.
  override func layout() {
    super.layout()

    guard let shown else { return }
    var area = bounds

    if !conflict.isHidden {
      let labelWidth = max(bounds.width - 24, 0)
      let labelHeight = conflict.sizeThatFits(NSSize(width: labelWidth, height: CGFloat.greatestFiniteMagnitude)).height
      area.size.height = max(bounds.height - labelHeight - 12, 0)
      conflict.frame = NSRect(x: 12, y: area.maxY + 6, width: labelWidth, height: labelHeight)
    }

    let margin = shown === quickLook ? 16.0 : 0
    shown.frame = NSRect(x: margin, y: margin, width: max(area.width - margin * 2, 0), height: max(area.height - margin * 2, 0))
  }

  func stop() {
    watch?.cancel()
    watch = nil
    reloading?.cancel()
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
  private func fileChanged() {
    reloading?.cancel()
    reloading = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, !Task.isCancelled, let url else { return }

      load(keepingScroll: true)
      onChange(url)
      watchFile()
    }
  }
}
