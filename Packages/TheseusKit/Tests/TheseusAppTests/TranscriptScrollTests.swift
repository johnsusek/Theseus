import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TestSupport
import Testing
import TheseusCore
@testable import TheseusApp

/// The transcript's place at its end as it opens, joins a window and loads its turns in batches.
@MainActor
struct TranscriptScrollTests {
  /// `turns` turns of a prompt and a long reply. The last turn's call returns more than one render batch, so it opens alone.
  func conversation(turns: Int, heavyLast: Bool = false) throws -> TranscriptInput {
    var frames: [JSONValue] = []

    for turn in 0..<turns {
      let time = String(format: "10:%02d:00", turn)
      frames.append(prompt("Question \(turn)", at: time))

      if heavyLast, turn == turns - 1 {
        frames += [call("read\(turn)", "Read", ["file_path": "/tmp/big.txt"], at: time), returned("read\(turn)", String(repeating: "x", count: 80_000), at: time)]
      }

      frames += [said((0..<12).map { "Line \($0) of the answer to question \(turn), long enough to wrap in the column." }.joined(separator: "\n\n")), finished()]
    }

    return TranscriptInput(transcript: try transcript(frames))
  }

  func makeWindow(_ view: NSView, height: CGFloat = 800) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: height), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    view.frame = window.contentView?.bounds ?? .zero
    view.autoresizingMask = [.width, .height]
    window.contentView?.addSubview(view)
    view.layoutSubtreeIfNeeded()
    return window
  }

  func scroll(_ view: TranscriptView) throws -> TranscriptScrollView { try #require(view.textView.enclosingScrollView as? TranscriptScrollView) }

  @Test func staysAtTheEndWhenShownBeforeJoiningAWindow() throws {
    let view = TranscriptView()
    view.frame = NSRect(x: 0, y: 0, width: 900, height: 800)
    view.show(try conversation(turns: 8), requests: [], projectName: "Test")
    let window = makeWindow(view)

    #expect(try scroll(view).isPinned)
    withExtendedLifetime(window) {}
  }

  @Test func laysOutTheTextOnScreenAsItOpens() throws {
    let view = TranscriptView()
    let window = makeWindow(view)
    // About a screen and a half, which TextKit 2 first lays out from the top.
    view.show(try conversation(turns: 2), requests: [], projectName: "Test")
    let scroll = try scroll(view)
    let layout = try #require(view.textView.textLayoutManager)
    let viewport = try #require(layout.textViewportLayoutController.viewportRange)
    var laidOut = CGRect.null

    layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
      guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }

      laidOut = laidOut.union(fragment.layoutFragmentFrame)
      return true
    }

    let origin = view.textView.textContainerOrigin.y
    let visible = scroll.contentView.bounds
    #expect(laidOut.minY + origin <= visible.minY + scroll.contentInsets.top)
    #expect(laidOut.maxY + origin >= visible.maxY - scroll.contentInsets.bottom - view.textView.textContainerInset.height - 8)
    withExtendedLifetime(window) {}
  }

  @Test func loadsEarlierTurnsUntilTheViewIsFull() async throws {
    let view = TranscriptView()
    let window = makeWindow(view, height: 1400)
    view.show(try conversation(turns: 10, heavyLast: true), requests: [], projectName: "Test")

    for _ in 0..<20 where !view.textView.string.contains("Question 7") { try await Task.sleep(for: .milliseconds(10)) }

    let scroll = try scroll(view)
    #expect(view.textView.string.contains("Question 7"))
    #expect(view.textView.frame.height > scroll.contentView.bounds.height)
    #expect(scroll.isPinned)
    withExtendedLifetime(window) {}
  }
}
