import AppKit
import Quartz
import UniformTypeIdentifiers
import WebKit

/// The file a Viewer shows. Markdown is drawn the way GitHub draws it, code in a language highlight.js knows is colored as the
/// transcript colors it, and anything else goes through Quick Look. It follows the file as it changes on disk, and says so when the
/// file is gone.
final class ViewerFileView: NSView, WKNavigationDelegate, NSTextViewDelegate {
  private static let markdownExtensions: Set = ["md", "markdown", "mdown", "mkd"]
  /// Larger code files go through Quick Look, since highlight.js runs on the main thread.
  private static let largestCode = 512_000

  private(set) var url: URL?
  /// The file changed on disk.
  var onChange: (URL) -> Void = { _ in }
  /// A link to show in the Viewer.
  var onLink: (ViewerTarget) -> Void = { _ in }
  /// The file's context menu, above WebKit's for Markdown.
  var menuItems: () -> [NSMenuItem] = { [] }
  private let pages = MarkdownSchemeHandler()
  private lazy var webView = markdownView()
  private lazy var quickLook = QLPreviewView(frame: .zero, style: .normal)!
  private lazy var codeText = codeTextView()
  private lazy var code = codeScrollView()
  /// The language of the code file showing, nil for any other file.
  private var language: String?
  private let missing = ViewerPlaceholder()
  private var watch: DispatchSourceFileSystemObject?
  private var reloading: Task<Void, Never>?
  private var isMissing = false

  var isMarkdown: Bool { url.map { Self.markdownExtensions.contains($0.pathExtension.lowercased()) } ?? false }
  /// Markdown and code have Find; Quick Look does not.
  var canFind: Bool { !isMissing && (isMarkdown || language != nil) }
  /// What takes the keyboard to scroll the file.
  var focusView: NSView {
    if isMissing { return self }

    if isMarkdown { return webView }

    return language == nil ? quickLook : codeText
  }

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

  /// Read-only, in the transcript's code font.
  private func codeTextView() -> NSTextView {
    let textView = NSTextView(usingTextLayoutManager: true)

    textView.isEditable = false
    textView.textContainerInset = NSSize(width: 12, height: 12)
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.textContainer?.widthTracksTextView = true
    textView.backgroundColor = .textBackgroundColor
    textView.delegate = self
    textView.setAccessibilityLabel(String(localized: .viewerFile))
    return textView
  }

  private func codeScrollView() -> NSScrollView {
    let scrollView = NSScrollView()

    scrollView.hasVerticalScroller = true
    scrollView.documentView = codeText
    return scrollView
  }

  /// The file's text and language, when highlight.js knows the language and the file is UTF-8 text no larger than `largestCode`.
  /// Images go through Quick Look though highlight.js reads some, such as SVG, as XML.
  private static func code(of url: URL) -> (text: String, language: String)? {
    guard let language = CodeHighlighter.language(ofFile: url.path), CodeHighlighter.knows(language), UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) != true else { return nil }
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestCode, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }

    return (text, language)
  }

  /// Shows `url`, and follows it on disk. A file already showing stays as it is.
  func show(_ url: URL) {
    guard url != self.url || isMissing != !FileManager.default.fileExists(atPath: url.path) else { return }

    self.url = url
    load(keepingScroll: false)
    watchFile()
  }

  func reload() { load(keepingScroll: true) }

  /// Reads the file again. A file that changed on disk keeps its scroll position; a newly shown one starts at the top.
  private func load(keepingScroll: Bool) {
    guard let url else { return }

    isMissing = !FileManager.default.fileExists(atPath: url.path)

    if isMissing {
      log.error("The Viewer's file \(url.path, privacy: .public) is gone")
      missing.show(symbol: "doc.questionmark", title: String(localized: .viewerFileMissing), detail: url.path)
    }

    let source = isMissing || isMarkdown ? nil : Self.code(of: url)
    language = source?.language

    var content: NSView = isMissing ? missing : isMarkdown ? webView : quickLook

    if source != nil { content = code }

    if content.superview !== self {
      subviews.forEach { $0.removeFromSuperview() }
      addSubview(content)
      needsLayout = true
    }

    guard !isMissing else { return }

    if isMarkdown {
      pages.document = url
      webView.load(URLRequest(url: MarkdownPage.address(of: url)))
    } else if let source {
      let origin = keepingScroll ? code.contentView.bounds.origin : .zero
      let text = CodeHighlighter.text(source.text, language: source.language, font: TranscriptStyle.code, color: .labelColor)

      text.addAttribute(.paragraphStyle, value: TranscriptStyle.paragraph(lineSpacing: TranscriptStyle.codeLineSpacing), range: NSRange(location: 0, length: text.length))
      codeText.textStorage?.setAttributedString(text)
      code.contentView.scroll(to: origin)
      code.reflectScrolledClipView(code.contentView)
    } else {
      quickLook.previewItem = url as NSURL
    }
  }

  /// The text's own menu, then the file's.
  func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
    let items = menuItems()

    if !items.isEmpty { menu.addItem(.separator()) }

    items.forEach(menu.addItem)
    return menu
  }

  /// Quick Look draws to its edges, so it gets a margin; Markdown has its own. The view may still be zero-sized when a file first shows,
  /// where `insetBy` would give a null rect, so the margin is clamped.
  override func layout() {
    super.layout()

    for view in subviews {
      if view === webView {
        webView.frame = bounds
        continue
      }

      let margin = view is QLPreviewView ? 16.0 : 0

      view.frame = NSRect(x: margin, y: margin, width: max(bounds.width - margin * 2, 0), height: max(bounds.height - margin * 2, 0))
    }
  }

  func stop() {
    watch?.cancel()
    watch = nil
    reloading?.cancel()
  }

  /// Watches the file's descriptor. A save that replaces the file, as many editors do, ends the watch, so every event starts a new one.
  private func watchFile() {
    watch?.cancel()
    watch = nil
    guard let url else { return }

    let descriptor = open(url.path, O_EVTONLY)
    guard descriptor >= 0 else { return }

    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.fileChanged() } }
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

      if isMissing || language != nil || !FileManager.default.fileExists(atPath: url.path) {
        load(keepingScroll: true)
      } else if !isMarkdown {
        quickLook.refreshPreviewItem()
      } else if webView.isLoading {
        webView.reload()
      } else {
        let body = (try? String(contentsOf: url, encoding: .utf8)).map(MarkdownPage.body) ?? String(localized: .viewerFileUnreadable(path: url.path))
        _ = try? await webView.callAsyncJavaScript("update(html)", arguments: ["html": body], contentWorld: .defaultClient)
      }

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
    guard !isMarkdown else {
      let configuration = WKFindConfiguration()
      configuration.backwards = backwards

      return webView.find(text, configuration: configuration) { result in
        if !result.matchFound { NSSound.beep() }
      }
    }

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
