import AppKit
import ClaudeEngine
import ClaudeWorkspace
@testable import ConversationKit
import Foundation
import TestSupport
import Testing
import TheseusCore

/// The transcript view as its lens changes: the document each lens shows, and the note for a lens with nothing to show.
@MainActor
struct TranscriptLensTests {
  let patch: JSONValue = [["oldStart": 1, "oldLines": 2, "newStart": 4, "newLines": 3, "lines": [" keep", "-old", "+new", "+more"]]]

  /// `turns` turns of a prompt and a long reply, with an edit in each turn named in `editing`.
  func conversation(turns: Int, editing: Set<Int> = []) throws -> TranscriptInput {
    var frames: [JSONValue] = []

    for turn in 0..<turns {
      let time = String(format: "10:%02d:00", turn)
      frames.append(prompt("Question \(turn)", at: time))

      if editing.contains(turn) {
        frames += [call("e\(turn)", "Edit", ["file_path": "/tmp/A.swift"], at: time), returned("e\(turn)", "done", output: ["structuredPatch": patch], at: time)]
      }

      frames += [said((0..<12).map { "Line \($0) of the answer to question \(turn), long enough to wrap in the column." }.joined(separator: "\n\n")), finished()]
    }

    return TranscriptInput(transcript: try transcript(frames))
  }

  func makeWindow(_ view: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    view.frame = window.contentView?.bounds ?? .zero
    view.autoresizingMask = [.width, .height]
    window.contentView?.addSubview(view)
    view.layoutSubtreeIfNeeded()
    return window
  }

  func isNoteShown(_ view: TranscriptView) -> Bool { view.subviews.contains { $0 is NSTextField && !$0.isHidden } }

  @Test func aLensWithNothingToShowEmptiesTheDocumentAndSaysSo() throws {
    let view = TranscriptView()
    let window = makeWindow(view)
    view.show(try conversation(turns: 8), requests: [], projectName: "Test")
    #expect(!view.textView.string.isEmpty && !isNoteShown(view))

    view.lens = .images
    #expect(view.textView.string.isEmpty && isNoteShown(view))

    view.lens = .transcript
    #expect(view.textView.string.contains("Question 7") && !isNoteShown(view))
    withExtendedLifetime(window) {}
  }

  @Test func theNoteStaysHiddenWhileNoConversationIsShown() throws {
    let view = TranscriptView()
    let window = makeWindow(view)
    view.lens = .diffs
    view.rebuild()
    #expect(!isNoteShown(view))

    view.show(try conversation(turns: 3), requests: [], projectName: "Test")
    #expect(isNoteShown(view))

    view.suspend()
    view.rebuild()
    #expect(!isNoteShown(view))
    withExtendedLifetime(window) {}
  }

  @Test func aLensChangedWhileReleasedShowsOnTheNextShow() throws {
    let view = TranscriptView()
    let window = makeWindow(view)
    let input = try conversation(turns: 30, editing: [2, 20, 28])
    view.show(input, requests: [], projectName: "Test")
    view.showTurn(10)

    view.suspend()
    view.lens = .diffs
    view.show(input, requests: [], projectName: "Test")
    #expect(["Question 2", "Question 20", "Question 28"].allSatisfy(view.textView.string.contains))
    #expect(!view.textView.string.contains("Line 0 of the answer"))

    view.suspend()
    view.lens = .transcript
    view.show(input, requests: [], projectName: "Test")
    #expect(view.textView.string.contains("Line 0 of the answer"))
    withExtendedLifetime(window) {}
  }
}
