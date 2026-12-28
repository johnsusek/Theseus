import AppKit
import Testing
import TheseusCore
@testable import TheseusUI

@MainActor
struct ViewerFileViewTests {
  @Test func opensTextForEditingAndReopensTheEditorAfterDiscard() throws {
    try withViewer { view, folder in
      let file = folder.appending(path: "notes")
      try Data("original".utf8).write(to: file)

      view.show(file)
      let editor = try #require(view.focusView as? NSTextView)
      #expect(editor.isEditable)
      #expect(view.dirtyDraftURLs.isEmpty)

      editor.insertText("local", replacementRange: NSRange(location: 0, length: 8))
      #expect(view.dirtyDraftURLs == [file])
      try view.saveDraft(at: file)
      #expect(try String(contentsOf: file, encoding: .utf8) == "local")

      editor.insertText("unsaved", replacementRange: NSRange(location: 0, length: 5))
      view.reload(discardingDraft: true)

      let reloaded = try #require(view.focusView as? NSTextView)
      #expect(reloaded.isEditable)
      #expect(reloaded.string == "local")
      #expect(view.dirtyDraftURLs.isEmpty)
    }
  }

  @Test func opensMarkdownInTheStyledEditorImmediately() throws {
    try withViewer { view, folder in
      let file = folder.appending(path: "README.md")
      try Data("# Heading".utf8).write(to: file)

      view.show(file)

      #expect(view.isEditing)
      #expect(view.subviews.contains { $0 is ViewerMarkdownEditor })
      #expect(view.dirtyDraftURLs.isEmpty)
    }
  }

  @Test func equivalentPathsShareTheDraftAndEditor() throws {
    try withViewer { view, folder in
      let file = folder.appending(path: "notes")
      let nested = folder.appending(path: "nested")
      try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
      let alternate = URL(filePath: nested.path + "/../notes")
      try Data("original".utf8).write(to: file)
      view.show(file)
      let editor = try #require(view.focusView as? NSTextView)
      editor.insertText("local", replacementRange: NSRange(location: 0, length: 8))

      #expect(view.hasDirtyDrafts)
      #expect(view.dirtyDraftURL(at: alternate) == file)
      #expect(view.dirtyDraftURLs(at: [alternate, nested]) == [file])
      view.show(alternate)
      #expect(view.focusView === editor)

      try view.saveDraft(at: alternate)
      #expect(try String(contentsOf: file, encoding: .utf8) == "local")
      #expect(!view.hasDirtyDrafts)
      view.closeDraft(at: file)
      #expect(!view.isEditing)
    }
  }

  @Test func showsReadOnlyTextAndUsesQuickLookForBinaryFiles() throws {
    try withViewer { view, folder in
      let text = folder.appending(path: "read-only.txt")
      try Data("read-only".utf8).write(to: text)
      try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: text.path)
      let binary = folder.appending(path: "binary")
      try Data([0, 1, 2]).write(to: binary)

      view.show(text)
      let source = try #require(view.focusView as? NSTextView)
      #expect(!source.isEditable)
      #expect(source.string == "read-only")

      view.show(binary)
      #expect(view.subviews.contains { $0 is ViewerQuickLookView })
      #expect(!view.isEditing)
    }
  }

  @Test func anEditOnASharedDraftReachesTheOtherEditorAndLeavesTheTypingOneAlone() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileViewTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appending(path: "notes")
    try Data("original".utf8).write(to: file)
    let views = [ViewerFileView(), ViewerFileView()]
    let windows = views.map { view in
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.contentView = view
      return window
    }
    defer {
      for view in views { view.stop() }

      for window in windows { window.close() }

      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    for view in views { view.show(file) }

    let typing = try #require(views[0].focusView as? NSTextView)
    let other = try #require(views[1].focusView as? NSTextView)
    typing.insertText("local", replacementRange: NSRange(location: 0, length: 8))
    // Text the typing editor has that the draft has not taken yet, which an echo of its own edit would wipe out.
    typing.textStorage?.append(NSAttributedString(string: " and more"))
    typing.setSelectedRange(NSRange(location: 2, length: 0))

    try await Task.sleep(for: .milliseconds(50))

    #expect(typing.string == "local and more")
    #expect(typing.selectedRange() == NSRange(location: 2, length: 0))
    #expect(other.string == "local")
    #expect(views[1].dirtyDraftURLs == [file])
  }

  /// Each file has just been shown when its place is revealed, as when a link opens it. Lines wrap, so their heights are uneven.
  @Test(arguments: [("notes.txt", FilePlace.line(300)), ("notes.md", .line(600)), ("notes.md", .anchor("heading-300")), ("notes.txt", .line(1))])
  func revealsAPlaceInTheMiddle(name: String, place: FilePlace) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileViewTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appending(path: name)
    let lines = (1...600).map { "\(name.hasSuffix("md") ? "# Heading" : "Line") \($0)\n" + String(repeating: "word ", count: $0 % 7 * 20) }
    try Data(lines.joined(separator: "\n").utf8).write(to: file)
    let view = ViewerFileView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()

      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    /// How far the selection's first line sits from the middle, or the top of the text from the top of the view for line 1.
    func distance() -> CGFloat? {
      guard let textView = view.focusView as? NSTextView, let scroll = textView.enclosingScrollView else { return nil }

      let visible = scroll.contentView.bounds
      let inset = scroll.contentInsets.top

      if place == .line(1) { return textView.selectedRange().length > 0 ? abs(visible.minY + inset) : nil }

      let screenRect = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
      return abs(textView.convert(window.convertFromScreen(screenRect), from: nil).midY - (visible.minY + (visible.height + inset) / 2))
    }

    view.show(file)
    view.reveal(place)
    let deadline = Date.now + 10

    while distance().map({ $0 >= 30 }) ?? true, Date.now < deadline { try await Task.sleep(for: .milliseconds(50)) }

    // What the layout still moves after the reveal must not take the line away again.
    try await Task.sleep(for: .milliseconds(300))
    #expect(try #require(distance()) < 30)
  }

  /// Coloring a file's source drops its layout, which must not move the line it opened at.
  @Test func aRevealedLineStaysPutWhenTheSourceIsColored() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileViewTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appending(path: "Package.swift")
    let lines = (1...600).map { "let value\($0) = \($0) // " + String(repeating: "word ", count: $0 % 7 * 12) }
    try Data(lines.joined(separator: "\n").utf8).write(to: file)
    let view = ViewerFileView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1340, height: 920), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      view.stop()
      window.close()

      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    view.show(file)
    view.reveal(.line(300))
    let textView = try #require(view.focusView as? NSTextView)
    let deadline = Date.now + 10

    while textView.selectedRange().length == 0 || textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor, Date.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }

    let layout = try #require(textView.textLayoutManager)
    let content = try #require(layout.textContentManager)
    let start = try #require(content.location(content.documentRange.location, offsetBy: textView.selectedRange().location))
    let clip = try #require(textView.enclosingScrollView).contentView.bounds

    // The first look after an edit has no positions yet, so the drift shows on a later one.
    for _ in 0..<3 {
      let line = try #require(layout.textLayoutFragment(for: start)).layoutFragmentFrame
      #expect(abs(line.minY - clip.midY) < 40)
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  private func withViewer(_ use: (ViewerFileView, URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileViewTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let view = ViewerFileView()
    defer {
      view.stop()

      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    try use(view, folder)
  }
}
