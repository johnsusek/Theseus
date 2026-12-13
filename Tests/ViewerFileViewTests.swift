import AppKit
import Testing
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

  @Test func pinnedFilesShareTheirDraftAcrossViews() throws {
    try withViewer { first, folder in
      let file = folder.appending(path: "notes")
      try Data("original".utf8).write(to: file)
      let shared = ViewerSharedEditors()
      let second = ViewerFileView()
      defer { second.stop() }

      for view in [first, second] {
        view.shared = shared
        view.isShared = { _ in true }
      }

      first.show(file)
      let editor = try #require(first.focusView as? NSTextView)
      editor.insertText("local", replacementRange: NSRange(location: 0, length: 8))
      second.show(file)

      #expect(second.focusView === editor)
      #expect(second.dirtyDraftURL(at: file) == file)
      #expect(first.dirtyDraftURLs.isEmpty)
      #expect(shared.dirtyDraftURLs == [file])

      first.unshare(file)
      #expect(first.dirtyDraftURLs == [file])
      #expect(second.dirtyDraftURL(at: file) == nil)

      first.isShared = { _ in false }
      first.share(file)
      #expect(shared.dirtyDraftURLs == [file])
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

  private func withViewer(_ use: (ViewerFileView, URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileViewTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let view = ViewerFileView()
    defer {
      view.stop()
      try? FileManager.default.removeItem(at: folder)
    }

    try use(view, folder)
  }
}
