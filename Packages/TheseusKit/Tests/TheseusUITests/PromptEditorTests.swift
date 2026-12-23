import AppKit
import Testing
import TheseusCore
@testable import TheseusUI

@MainActor
struct PromptEditorTests {
  @Test func buildsItsTextViewBeforeAWindow() {
    #expect(PromptEditor().textView != nil)
  }

  @Test func replacingTextReportsAChangeAndPlacesTheCaret() throws {
    let editor = PromptEditor()
    let textView = try #require(editor.textView)
    var changes = 0
    editor.onChange = { changes += 1 }

    editor.replace(NSRange(location: 0, length: 0), with: "- one\n- two", caret: 3)

    #expect(editor.text == "- one\n- two")
    #expect(textView.selectedRange() == NSRange(location: 3, length: 0))
    #expect(changes == 1)
    #expect(editor.contentHeight > PromptEditor.inset * 2)
  }

  /// An editor with two commands whose draft has the keyboard, in a window off every screen.
  private func editorWithCommands() throws -> (PromptEditor, NSTextView, SlashCommandMenu, NSWindow) {
    let editor = PromptEditor()
    editor.commands = { SkillSnapshot(loadable: [], commands: [.init(name: "goal", description: "", builtin: true), .init(name: "loop", description: "Run on an interval", argumentHint: "[interval]", builtin: true)]) }
    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 400, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView?.addSubview(editor)
    let textView = try #require(editor.textView)
    window.makeFirstResponder(textView)
    return (editor, textView, try #require(editor.slash), window)
  }

  @Test func typingASlashListsCommandsAndReturnPicksTheHighlightedOne() throws {
    let (editor, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/", replacementRange: textView.selectedRange())
    #expect(slash.menu.isShown)
    #expect(slash.menu.highlighted == 0)

    #expect(slash.perform(#selector(NSResponder.moveDown(_:))))
    #expect(slash.perform(#selector(NSResponder.insertNewline(_:))))
    #expect(editor.text == "/loop ")
    #expect(!slash.menu.isShown)
    #expect(slash.hint.stringValue == "[interval]")
    #expect(!slash.hint.isHidden)

    textView.insertText("5m", replacementRange: textView.selectedRange())
    #expect(slash.hint.isHidden)
    #expect(!slash.perform(#selector(NSResponder.insertNewline(_:))))
  }

  @Test func escapeClosesTheMenuForTheRestOfTheWord() throws {
    let (_, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/", replacementRange: textView.selectedRange())
    #expect(slash.perform(#selector(NSResponder.cancelOperation(_:))))
    #expect(!slash.menu.isShown)

    textView.insertText("l", replacementRange: textView.selectedRange())
    #expect(!slash.menu.isShown)
  }

  @Test func aDraftTheAppSetsOpensNoMenu() throws {
    let (editor, _, slash, window) = try editorWithCommands()
    defer { window.close() }

    editor.replace(NSRange(location: 0, length: 0), with: "/lo", caret: 3)
    #expect(!slash.menu.isShown)
  }

  @Test func aDraftSetAgainFromItsChangeHandlerOpensNoMenu() throws {
    let (editor, _, slash, window) = try editorWithCommands()
    defer { window.close() }

    editor.onChange = { [unowned editor] in
      guard editor.text.hasPrefix("x:") else { return }

      editor.replace(NSRange(location: 0, length: 2), with: "", caret: 3)
    }
    editor.replace(NSRange(location: 0, length: 0), with: "x:/lo", caret: 5)
    #expect(editor.text == "/lo")
    #expect(!slash.menu.isShown)
  }

  @Test func takingTheDraftOutOfItsWindowClosesTheMenu() throws {
    let (editor, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/", replacementRange: textView.selectedRange())
    #expect(slash.menu.isShown)

    editor.removeFromSuperview()
    #expect(!slash.menu.isShown)
  }

  @Test func aClickThatSelectsNoRowKeepsTheHighlight() throws {
    let (_, textView, _, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/", replacementRange: textView.selectedRange())
    let glass = try #require(window.childWindows?.first?.contentView as? NSGlassEffectView)
    let table = try #require((glass.contentView as? NSScrollView)?.documentView as? NSTableView)
    #expect(table.delegate?.tableView?(table, selectionIndexesForProposedSelection: []) == [0])
    #expect(table.delegate?.tableView?(table, selectionIndexesForProposedSelection: [1]) == [1])
  }

  @Test func aClickOnTheHintGoesThroughToTheDraft() throws {
    let (_, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/l", replacementRange: textView.selectedRange())
    #expect(slash.perform(#selector(NSResponder.insertNewline(_:))))
    #expect(!slash.hint.isHidden)
    #expect(!slash.hint.frame.isEmpty)
    #expect(slash.hint.hitTest(NSPoint(x: slash.hint.frame.midX, y: slash.hint.frame.midY)) == nil)
  }

  @Test func composingWithAnInputMethodEndsTheHint() throws {
    let (_, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/l", replacementRange: textView.selectedRange())
    #expect(slash.perform(#selector(NSResponder.insertNewline(_:))))
    #expect(!slash.hint.isHidden)

    textView.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(slash.hint.isHidden)
  }

  @Test func undoEndsTheHint() throws {
    let (editor, textView, slash, window) = try editorWithCommands()
    defer { window.close() }

    textView.insertText("/l", replacementRange: textView.selectedRange())
    #expect(slash.perform(#selector(NSResponder.insertNewline(_:))))
    #expect(!slash.hint.isHidden)

    try #require(textView.undoManager).undo()
    #expect(editor.text != "/loop ")
    #expect(slash.hint.isHidden)
  }
}
