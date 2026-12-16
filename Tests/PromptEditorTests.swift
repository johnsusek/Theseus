import AppKit
import Testing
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
}
