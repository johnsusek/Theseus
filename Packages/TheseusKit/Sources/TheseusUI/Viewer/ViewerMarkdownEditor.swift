import AppKit
import MarkdownEngine
import SwiftUI
import TheseusRenderer

/// Edits Markdown with live styling. The engine is a SwiftUI view, so the text lives in a model its hosting view watches.
final class ViewerMarkdownEditor: NSView, ViewerEditorView {
  @MainActor @Observable fileprivate final class Document {
    var text: String
    var imageRevision = 0

    init(text: String) { self.text = text }
  }

  private struct Editor: View {
    @Bindable var document: Document
    let documentId: String
    let images: ViewerMarkdownImages
    let onEdit: (String) -> Void
    let menuItems: () -> [NSMenuItem]
    let onLink: (String, Bool) -> Void

    var body: some View {
      let text = Binding(get: { document.text }, set: { text in
        // Compared as bytes, as the draft does, so an edit that only changes Unicode normalization still reaches it.
        guard !text.utf8.elementsEqual(document.text.utf8) else { return }

        document.text = text
        onEdit(text)
      })

      return GeometryReader { geometry in
        let configuration = configuration(for: geometry.size.width)

        NativeTextViewWrapper(text: text, configuration: configuration, fontName: NSFont.systemFont(ofSize: 0).fontName, fontSize: TranscriptSettings.shared.size, documentId: documentId, onLinkActivation: follow, onBuildContextMenu: { menu, _ in
          let items = menuItems()

          if !items.isEmpty { menu.addItem(.separator()) }

          items.forEach(menu.addItem)
          return menu
        })
      }
    }

    /// Hands a link to the host, but leaves a plain `#anchor` to the engine, which scrolls to it. A `[[name]]` link is `name.md` beside
    /// this file, as memory files link each other.
    private func follow(_ activation: MarkdownLinkActivation) -> Bool {
      let external = activation.modifierFlags.contains(.command)

      if activation.kind == .wikiLink {
        onLink(SiblingWikiLinks.file(activation.destination, beside: documentId).absoluteString, external)
        return true
      }

      if activation.destination.hasPrefix("#") && !external { return false }

      var destination = activation.destination

      if activation.kind == .autolink, URL(string: destination)?.scheme == nil { destination = "https://" + destination }

      onLink(destination, external)
      return true
    }

    /// Lays the text out like the transcript: a centered column `TranscriptStyle.columnWidth` wide, with the side margin also above it.
    private func configuration(for width: CGFloat) -> MarkdownEditorConfiguration {
      let margin = min(TranscriptStyle.columnMargin, width / 4)
      var configuration = ViewerMarkdownEditor.configuration
      configuration.textInsets.horizontal = max(margin, (width - TranscriptStyle.columnWidth) / 2)
      configuration.textInsets.vertical = margin
      configuration.services.images = ViewerMarkdownImages.Provider(images: images, revision: document.imageRevision)
      configuration.services.wikiLinks = SiblingWikiLinks(document: documentId)
      return configuration
    }
  }

  private static let configuration = {
    var configuration = MarkdownEditorConfiguration.theseus
    configuration.spellChecking = .init(continuousSpellChecking: false, grammarChecking: false, automaticSpellingCorrection: false, automaticQuoteSubstitution: false)
    configuration.externalEditUndoName = String(localized: .Components.viewerEditorDiskChange)
    return configuration
  }()

  private let document: Document
  private let images: ViewerMarkdownImages
  var onEdit: (String) -> Void = { _ in }
  var menuItems: () -> [NSMenuItem] = { [] }
  var onLink: (String, Bool) -> Void = { _, _ in }
  /// Called once, when the engine has made its text view.
  var onTextView: () -> Void = {}
  private var hasTextView = false
  private var focusWatch: NSKeyValueObservation?
  var topInset: CGFloat = 0 {
    didSet { needsLayout = true }
  }

  /// The engine keeps its text view private, so Find and focus look it up in the hosted view tree.
  var editingText: NSTextView? {
    var pending: [NSView] = [self]

    while !pending.isEmpty {
      let view = pending.removeFirst()

      if let textView = view as? NSTextView { return textView }

      pending.append(contentsOf: view.subviews)
    }

    return nil
  }

  init(text: String, documentId: String) {
    let document = Document(text: text)
    self.document = document
    images = ViewerMarkdownImages(file: URL(filePath: documentId)) { [weak document] in document?.imageRevision += 1 }
    super.init(frame: .zero)

    let hosting = NSHostingView(rootView: Editor(
      document: document, documentId: documentId, images: images,
      onEdit: { [weak self] text in self?.onEdit(text) }, menuItems: { [weak self] in self?.allMenuItems() ?? [] },
      onLink: { [weak self] target, external in self?.onLink(target, external) }
    ))
    hosting.sizingOptions = []
    // The engine's scroll view reaches under the toolbar and takes `topInset` as its own.
    hosting.safeAreaRegions = []
    addSubview(hosting)
    setAccessibilityLabel(String(localized: .Components.viewerFile))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerMarkdownEditor is built in code") }

  override func layout() {
    super.layout()
    // The engine makes its scroll view while the hosting view lays out.
    for view in subviews {
      view.frame = bounds
      view.layoutSubtreeIfNeeded()
    }

    let textView = editingText
    textView?.enclosingScrollView?.setTopInset(topInset)
    guard textView != nil, !hasTextView else { return }

    hasTextView = true
    onTextView()
  }

  /// The engine's text view has no find bar and disables Find, so it gets AppKit's bar when it takes the keyboard. The engine builds
  /// it inside SwiftUI with no hook to set it up earlier.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    focusWatch = window?.observe(\.firstResponder, options: [.initial]) { [weak self] window, _ in
      MainActor.assumeIsolated {
        guard let textView = self?.editingText, window.firstResponder === textView, !textView.usesFindBar else { return }

        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
      }
    }
  }

  func reload(_ text: String) { document.text = text }

  /// Shows the local images as they now are on disk.
  func reloadImages() { images.recheck() }

  /// The host's items, after Load Remote Images while the file holds remote images that have not loaded.
  private func allMenuItems() -> [NSMenuItem] {
    guard images.hasBlockedRemote else { return menuItems() }

    let load = NSMenuItem(title: String(localized: .Components.viewerEditorLoadRemoteImages), action: #selector(loadRemoteImages), keyEquivalent: "")
    load.target = self
    return [load] + menuItems()
  }

  @objc private func loadRemoteImages() { images.loadRemote() }
}

/// Makes a `[[name]]` link clickable when `name.md` sits beside the document. Only styling asks it, so the file's text never changes.
private struct SiblingWikiLinks: WikiLinkResolver {
  let document: String

  static func file(_ name: String, beside document: String) -> URL { URL(filePath: document).deletingLastPathComponent().appending(path: name + ".md") }

  func resolve(displayName: String, range: NSRange) -> WikiLinkResolution? {
    let exists = FileManager.default.fileExists(atPath: Self.file(displayName, beside: document).path)
    return WikiLinkResolution(id: displayName, exists: exists)
  }
}
