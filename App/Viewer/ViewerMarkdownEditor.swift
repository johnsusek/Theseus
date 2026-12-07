import AppKit
import MarkdownEngine
import MarkdownEngineCodeBlocks
import SwiftUI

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

    var body: some View {
      let text = Binding(get: { document.text }, set: { text in
        guard text != document.text else { return }

        document.text = text
        onEdit(text)
      })

      var configuration = ViewerMarkdownEditor.configuration
      configuration.services.images = ViewerMarkdownImages.Provider(images: images, revision: document.imageRevision)

      return NativeTextViewWrapper(text: text, configuration: configuration, fontName: NSFont.systemFont(ofSize: 0).fontName, fontSize: 14, documentId: documentId, onBuildContextMenu: { menu, _ in
        let items = menuItems()

        if !items.isEmpty { menu.addItem(.separator()) }

        items.forEach(menu.addItem)
        return menu
      })
    }
  }

  private static let configuration = {
    var configuration = MarkdownEditorConfiguration.default
    configuration.services.syntaxHighlighter = HighlightJSBridge()
    configuration.extensions = [StrikethroughExtension()]
    configuration.rendersReadmeHTML = true
    configuration.textInsets = TextInsets(horizontal: 12, vertical: 12)
    return configuration
  }()

  private let document: Document
  var onEdit: (String) -> Void = { _ in }
  var menuItems: () -> [NSMenuItem] = { [] }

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
    document = Document(text: text)
    super.init(frame: .zero)

    let images = ViewerMarkdownImages(file: URL(filePath: documentId)) { [weak document] in document?.imageRevision += 1 }
    let hosting = NSHostingView(rootView: Editor(document: document, documentId: documentId, images: images, onEdit: { [weak self] text in self?.onEdit(text) }, menuItems: { [weak self] in self?.menuItems() ?? [] }))
    hosting.sizingOptions = []
    addSubview(hosting)
    setAccessibilityLabel(String(localized: .viewerFile))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerMarkdownEditor is built in code") }

  override func layout() {
    super.layout()
    subviews.forEach { $0.frame = bounds }
  }

  func reload(_ text: String) { document.text = text }
}
