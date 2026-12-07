import AppKit
import UniformTypeIdentifiers
import WebKit

/// An editor for one file's draft: plain text with syntax colors, or Markdown with live styling.
@MainActor protocol ViewerEditorView: NSView {
  var onEdit: (String) -> Void { get set }
  var editingText: NSTextView? { get }
  func reload(_ text: String)
}

extension ViewerSourceView: ViewerEditorView {
  var editingText: NSTextView? { textView }

  func reload(_ text: String) { show(text, language: language, keepingScroll: true) }
}

/// Shows the selected file and keeps each open editor's draft, selection and undo history.
final class ViewerFileView: NSView, WKNavigationDelegate {
  private static let markdownExtensions: Set = ["md", "markdown", "mdown", "mkd"]

  private final class Editor {
    let draft: ViewerFileDraft
    let view: any ViewerEditorView
    var isEditing = true
    var hasConflict = false

    init(draft: ViewerFileDraft, view: any ViewerEditorView) {
      self.draft = draft
      self.view = view
    }
  }

  private var url: URL?
  var onChange: (URL) -> Void = { _ in }
  var onEditingChange: () -> Void = {}
  var onFind: (Any?) -> Void = { _ in }
  /// A link to show in the Viewer.
  var onLink: (ViewerTarget) -> Void = { _ in }
  /// The file's context menu, above WebKit's for Markdown.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let pages = MarkdownSchemeHandler()
  private lazy var webView = markdownView()
  private let quickLook = ViewerQuickLookView()
  private var preview: ViewerSourceView?
  private var editors: [String: Editor] = [:]
  private var shown: NSView?
  private var presentingMarkdown = false
  private let missing = ViewerPlaceholder()
  private lazy var conflict = conflictLabel()
  private var watch: DispatchSourceFileSystemObject?
  private var reloading: Task<Void, Never>?
  private var updatingMarkdown: Task<Void, Never>?
  private var isMissing = false
  private var isWritableText = false

  private var editor: Editor? { url.flatMap { editors[$0.path] } }
  private var isMarkdown: Bool { url.map { Self.markdownExtensions.contains($0.pathExtension.lowercased()) } ?? false }
  var canFind: Bool { presentingMarkdown || shown is any ViewerEditorView }
  var focusView: NSView { (shown as? any ViewerEditorView)?.editingText ?? shown ?? self }
  var canEdit: Bool { isWritableText || editor?.draft.isDirty == true }
  var isEditing: Bool { editor?.isEditing == true }
  var dirtyDraftURLs: [URL] { editors.values.filter(\.draft.isDirty).map(\.draft.url) }

  /// The page's own scripts are off; GitHub's additions run in the app's script world.
  private func markdownView() -> ViewerWebView {
    let configuration = WKWebViewConfiguration()

    configuration.setURLSchemeHandler(pages, forURLScheme: MarkdownPage.scheme)
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    MarkdownPage.scripts.forEach(configuration.userContentController.addUserScript)

    let webView = ViewerWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = self
    webView.menuItems = { [unowned self] in menuItems() }
    webView.setAccessibilityLabel(String(localized: .viewerFile))
    return webView
  }

  private func sourceView() -> ViewerSourceView {
    let source = ViewerSourceView()

    source.menuItems = { [weak self] in self?.menuItems() ?? [] }
    source.textView.onFind = { [weak self] sender in self?.onFind(sender) }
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
    default: language = CodeHighlighter.language(ofFile: url.path)
    }

    guard let language, CodeHighlighter.knows(language) else { return nil }
    return language
  }

  /// Shows `url`, and follows it on disk. A file already showing stays as it is.
  func show(_ url: URL) {
    guard url != self.url || isMissing != !FileManager.default.fileExists(atPath: url.path) else { return }

    reloading?.cancel()
    self.url = url
    load(keepingScroll: false)
    watchFile()
  }

  func reload() { load(keepingScroll: true) }

  func beginEditing() throws {
    guard let url else { return }

    if let editor {
      editor.isEditing = true
    } else {
      let draft = try ViewerFileDraft(contentsOf: url)
      let view: any ViewerEditorView

      if isMarkdown {
        let markdown = ViewerMarkdownEditor(text: draft.text, documentId: url.path)
        markdown.menuItems = { [weak self] in self?.menuItems() ?? [] }
        view = markdown
      } else {
        let source = (shown as? ViewerSourceView) ?? sourceView()

        if source === preview { preview = nil }

        if source !== shown || !source.textView.string.utf8.elementsEqual(draft.text.utf8) {
          source.show(draft.text, language: Self.language(of: url), keepingScroll: source === shown)
        }

        view = source
      }

      let editor = Editor(draft: draft, view: view)

      view.onEdit = { [weak self, weak editor] text in
        guard let self, let editor else { return }

        let wasDirty = editor.draft.isDirty
        editor.draft.text = text

        if editor.draft.isDirty != wasDirty {
          updateConflict()
          onEditingChange()
        }
      }
      editors[url.path] = editor
    }

    present(url, keepingScroll: true)
    onEditingChange()
  }

  func showPreview() {
    guard let url, let editor else { return }

    editor.isEditing = false
    present(url, keepingScroll: true)
    onEditingChange()
  }

  func saveDraft(at url: URL) throws {
    guard let editor = editors[url.path], editor.draft.isDirty else { return }

    do {
      try editor.draft.save()
    } catch {
      if (error as? ViewerFileDraft.Failure) == .changedOnDisk {
        editor.hasConflict = true
        updateConflict()
        onEditingChange()
      }

      throw error
    }

    editor.hasConflict = false
    editor.view.editingText?.breakUndoCoalescing()

    if editor === self.editor { watchFile() }

    updateConflict()
    onChange(url)
    onEditingChange()
  }

  func closeDraft(at url: URL) {
    guard editors.removeValue(forKey: url.path) != nil else { return }

    if self.url?.path == url.path { load(keepingScroll: true) }

    onEditingChange()
  }

  /// Reads a disk change into a clean draft. Local edits survive even if the path disappears.
  private func load(keepingScroll: Bool) {
    guard let url else { return }

    let before = (canEdit, isEditing, editor?.hasConflict)
    isMissing = !FileManager.default.fileExists(atPath: url.path)
    isWritableText = !isMissing && ViewerFileDraft.canEdit(url)

    if let editor {
      do {
        if try editor.draft.refreshFromDisk() { editor.view.reload(editor.draft.text) }

        editor.hasConflict = false
      } catch {
        if editor.draft.isDirty { editor.hasConflict = true } else { editors.removeValue(forKey: url.path) }
      }
    }

    present(url, keepingScroll: keepingScroll)

    if before != (canEdit, isEditing, editor?.hasConflict) { onEditingChange() }
  }

  private func present(_ url: URL, keepingScroll: Bool) {
    updatingMarkdown?.cancel()
    let wasMarkdown = presentingMarkdown
    presentingMarkdown = false
    pages.source = nil
    updateConflict()

    if let editor, editor.isEditing || (!isMarkdown && (!isMissing || editor.draft.isDirty)) {
      (editor.view as? ViewerSourceView)?.textView.isEditable = editor.isEditing
      return display(editor.view)
    }

    if isMarkdown, !isMissing || editor?.draft.isDirty == true {
      let updateInPlace = keepingScroll && wasMarkdown && !webView.isLoading
      presentingMarkdown = true
      pages.document = url
      pages.source = editor?.draft.isDirty == true ? editor?.draft.text : nil
      display(webView)

      if !updateInPlace {
        webView.load(URLRequest(url: MarkdownPage.address(of: url)))
        return
      }

      let source = pages.source ?? (try? String(contentsOf: url, encoding: .utf8))
      let body = source.map(MarkdownPage.body) ?? String(localized: .viewerFileUnreadable(path: url.path))

      updatingMarkdown = Task { [weak self] in
        guard let self, !Task.isCancelled else { return }
        _ = try? await webView.callAsyncJavaScript("update(html)", arguments: ["html": body], contentWorld: .defaultClient)
      }
      return
    }

    if isMissing {
      log.error("The Viewer's file \(url.path, privacy: .public) is gone")
      missing.show(symbol: "doc.questionmark", title: String(localized: .viewerFileMissing), detail: url.path)
      return display(missing)
    }

    if let language = Self.language(of: url), UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) != true,
       let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
       values.isRegularFile == true, let size = values.fileSize, size <= ViewerSourceView.largestHighlight,
       let text = try? String(contentsOf: url, encoding: .utf8) {
      let source = preview ?? sourceView()
      preview = source
      source.show(text, language: language, keepingScroll: keepingScroll && shown === source)
      return display(source)
    }

    display(quickLook)
    quickLook.show(url)
  }

  private func display(_ view: NSView) {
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
    updatingMarkdown?.cancel()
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

  /// Waits for a burst of writes to settle before reading the file again. Markdown swaps the article in place, so the scroll position stays.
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

  /// In-page anchors scroll. A web link shows in the Viewer, and so does a path link, resolved against the shown file's folder; a folder
  /// opens in Finder. Command-click opens the link in its default app instead.
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let link = action.request.url else { return .cancel }
    guard action.navigationType == .linkActivated else { return link.scheme == MarkdownPage.scheme ? .allow : .cancel }

    let isCommand = action.modifierFlags.contains(.command)
    let string = link.scheme == MarkdownPage.scheme ? link.path(percentEncoded: false) : link.absoluteString

    guard let url, let target = FilePaths.target(ofLink: string, in: url.deletingLastPathComponent()) else {
      if isCommand || !["http", "https"].contains(link.scheme?.lowercased()) {
        NSWorkspace.shared.open(link)
      } else {
        onLink(.page(link.absoluteString))
      }

      return .cancel
    }

    if target == url.standardizedFileURL { return .allow }

    var isFolder: ObjCBool = false

    if !FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder) {
      NSSound.beep()
    } else if isFolder.boolValue || isCommand {
      NSWorkspace.shared.open(target)
    } else {
      onLink(.file(target))
    }

    return .cancel
  }

  /// Finds the next or previous match in a Markdown or code file, wrapping around its end.
  func find(_ text: String, backwards: Bool) {
    guard canFind, !text.isEmpty else { return }
    guard !presentingMarkdown else {
      let configuration = WKFindConfiguration()
      configuration.backwards = backwards

      return webView.find(text, configuration: configuration) { result in
        if !result.matchFound { NSSound.beep() }
      }
    }

    guard let codeText = (shown as? any ViewerEditorView)?.editingText else { return }

    let source = codeText.string as NSString
    let selected = codeText.selectedRange()
    var options: NSString.CompareOptions = [.caseInsensitive]

    if backwards { options.insert(.backwards) }

    let ahead = backwards ? NSRange(location: 0, length: selected.location) : NSRange(location: selected.upperBound, length: source.length - selected.upperBound)
    var match = source.range(of: text, options: options, range: ahead)

    if match.location == NSNotFound { match = source.range(of: text, options: options) }

    guard match.location != NSNotFound else { return NSSound.beep() }

    codeText.setSelectedRange(match)
    codeText.scrollRangeToVisible(match)
    codeText.showFindIndicator(for: match)
  }
}
