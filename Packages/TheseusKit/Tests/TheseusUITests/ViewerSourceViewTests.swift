import AppKit
import Testing
@testable import TheseusUI

@MainActor
struct ViewerSourceViewTests {
  @Test func syntaxColorsKeepTheExactTextSelectionAndTextKit2() async throws {
    let source = "let sample = \"cafe\u{0301} 🧪\"\r\n"
    let view = ViewerSourceView()
    view.appearance = NSAppearance(named: .aqua)
    view.show(source, language: "swift", keepingScroll: false)
    let selection = NSRange(location: 4, length: 6)
    view.textView.setSelectedRange(selection)
    let storage = try #require(view.textView.textStorage)
    let defaultColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    // Long enough to outlast other tests that run the main run loop for seconds.
    let deadline = ContinuousClock.now + .seconds(10)

    while storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == defaultColor && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != defaultColor)
    #expect(view.textView.string.utf8.elementsEqual(source.utf8))
    #expect(view.textView.selectedRange() == selection)
    #expect(view.textView.textLayoutManager != nil)
  }

  @Test func undoAndRedoStayWithTheEditorThatChanged() throws {
    let first = ViewerSourceView()
    let second = ViewerSourceView()
    first.show("one", language: nil, keepingScroll: false)
    second.show("two", language: nil, keepingScroll: false)
    first.textView.isEditable = true
    second.textView.isEditable = true
    let undo = try #require(first.textView.undoManager)

    first.textView.insertText("One", replacementRange: NSRange(location: 0, length: 3))
    #expect(undo.canUndo)
    #expect(second.textView.undoManager?.canUndo == false)

    undo.undo()
    #expect(first.textView.string == "one")
    #expect(second.textView.string == "two")

    undo.redo()
    #expect(first.textView.string == "One")
    #expect(second.textView.string == "two")
  }

  @Test func linesAreNumberedByWhereTheyStart() {
    let lines = LineStarts("a\n\nb\r\nc\n")

    #expect(lines.count == 5)
    #expect([0, 1, 2, 3, 5, 6, 7, 8].map(lines.line) == [1, 1, 2, 3, 3, 4, 4, 5])
    #expect(LineStarts("").count == 1)
    #expect(LineStarts("a").count == 1)
  }

  @Test func rulerWidensForALongerLastNumberAndTheTextStaysBesideIt() throws {
    let view = ViewerSourceView()
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    view.wrapsLines = false
    view.show(String(repeating: "line\n", count: 9), language: nil, keepingScroll: false)
    view.layoutSubtreeIfNeeded()
    let ruler = try #require(view.verticalRulerView)
    let narrow = ruler.ruleThickness

    view.show(String(repeating: "line\n", count: 999), language: nil, keepingScroll: false)
    view.layoutSubtreeIfNeeded()
    #expect(ruler.ruleThickness > narrow)
    #expect(view.contentView.bounds.minX == -ruler.ruleThickness)
  }

  @Test func theTextStaysInTheAccessibilityTreeBesideTheRuler() {
    let view = ViewerSourceView()
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    view.show("line\n", language: nil, keepingScroll: false)
    view.layoutSubtreeIfNeeded()

    #expect(view.accessibilityChildren()?.contains { ($0 as AnyObject) === view.textView } == true)
  }

  @Test func theCaretsLineIsHighlightedWhileEditingWithNothingSelected() throws {
    let view = ViewerSourceView()
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    view.show("one\ntwo\n", language: nil, keepingScroll: false)
    view.layoutSubtreeIfNeeded()
    #expect(view.textView.currentLineFrame == nil)

    view.textView.isEditable = true
    let frames = try [0, 5, 8].map { offset in
      view.textView.setSelectedRange(NSRange(location: offset, length: 0))
      return try #require(view.textView.currentLineFrame)
    }

    #expect(frames[0].width == view.textView.bounds.width)
    #expect(frames[0].height > 0)
    #expect(frames[1].minY >= frames[0].maxY)
    #expect(frames[2].minY >= frames[1].maxY)
    #expect(frames[2].height > 0)

    view.textView.setSelectedRange(NSRange(location: 0, length: 3))
    #expect(view.textView.currentLineFrame == nil)
  }

  @Test func turningWrappingOffAndOnKeepsTextKit2() throws {
    let view = ViewerSourceView()
    view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    view.show(String(repeating: "long ", count: 200), language: nil, keepingScroll: false)
    view.layoutSubtreeIfNeeded()
    let container = try #require(view.textView.textContainer)
    let wrappedWidth = view.textView.frame.width

    view.wrapsLines = false
    view.layoutSubtreeIfNeeded()
    #expect(!container.widthTracksTextView)
    #expect(view.textView.frame.width > wrappedWidth)

    view.wrapsLines = true
    view.layoutSubtreeIfNeeded()
    #expect(container.widthTracksTextView)
    #expect(view.textView.frame.width == wrappedWidth)
    #expect(view.textView.textLayoutManager != nil)
  }
}
