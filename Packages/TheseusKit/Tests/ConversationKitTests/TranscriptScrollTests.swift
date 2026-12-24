import AppKit
import ClaudeEngine
import ClaudeWorkspace
@testable import ConversationKit
import Foundation
import TestSupport
import Testing
import TheseusCore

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

  @Test func holdsTheReadingLineWhileThinkingStreams() async throws {
    var frames: [JSONValue] = []

    for turn in 0..<8 {
      frames += [prompt("Question \(turn)", at: String(format: "10:%02d:00", turn)), said((0..<12).map { "Line \($0) of the answer to question \(turn), long enough to wrap in the column." }.joined(separator: "\n\n")), finished()]
    }

    frames += [prompt("Question 8", at: "10:08:00"), call("list", "Bash", ["command": "ls"], at: "10:08:01"), returned("list", "a\nb", at: "10:08:02")]
    var input = TranscriptInput(transcript: try transcript(frames), isLive: true)
    input.activity = Activity(text: "Thinking", since: .now)
    let view = TranscriptView()
    let window = makeWindow(view)
    view.show(input, requests: [], projectName: "Test")
    let storage = try #require(view.textView.textStorage)
    var group: String?

    storage.enumerateAttribute(.toggle, in: NSRange(location: 0, length: storage.length), options: .reverse) { value, range, stop in
      guard let id = value as? String, (storage.string as NSString).substring(with: range).contains("Thinking") else { return }

      group = id
      stop.pointee = true
    }

    view.textView.onToggle(try #require(group))
    let scroll = try scroll(view)
    var thought = ""
    var lines: Set<String> = []

    for step in 0..<40 {
      thought += "More thinking in step \(step), which runs long enough to wrap onto a second line of the column now and then. "
      if step % 6 == 5 { thought += "\n\n" }
      view.showStreaming([.thinking(thought)])
      try await Task.sleep(for: .milliseconds(5))

      if step == 10 {
        var proposed = scroll.contentView.bounds
        proposed.origin.y -= 80
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
      }

      if step >= 10, case .line(let offset, let below) = scroll.position { lines.insert("\(offset)+\(Int(below))") }
    }

    #expect(lines.count == 1, "the line at the top moved: \(lines)")
    withExtendedLifetime(window) {}
  }

  @Test func shortTextRestsOnTheBottomAsThinkingOpensAndStreams() throws {
    var input = TranscriptInput(transcript: try transcript([prompt("Question 0", at: "10:00:00"), said("Answer"), finished(), prompt("Question 1", at: "10:01:00"), call("list", "Bash", ["command": "ls"], at: "10:01:01"), returned("list", "a\nb", at: "10:01:02")]), isLive: true)
    input.activity = Activity(text: "Thinking", since: .now)
    let view = TranscriptView()
    let window = makeWindow(view, height: 1200)
    view.show(input, requests: [], projectName: "Test")
    let storage = try #require(view.textView.textStorage)
    var group: String?

    storage.enumerateAttribute(.toggle, in: NSRange(location: 0, length: storage.length), options: .reverse) { value, range, stop in
      guard let id = value as? String, (storage.string as NSString).substring(with: range).contains("Thinking") else { return }

      group = id
      stop.pointee = true
    }

    view.textView.onToggle(try #require(group))
    view.showStreaming([.thinking((0..<6).map { "Thought \($0), which runs long enough to wrap onto a second line of the column." }.joined(separator: "\n\n"))])
    let clip = try scroll(view).contentView

    #expect(abs(clip.bounds.minY - clip.constrainBoundsRect(clip.bounds).minY) < 1)
    withExtendedLifetime(window) {}
  }

  /// A prompt and a turn of two tool calls, shorter than the view while the first call's output is closed.
  func toolTurn(outputLines: Int, live: Bool) throws -> TranscriptInput {
    let output = (0..<outputLines).map { "output line \($0) of the command, long enough to wrap in the column when it is repeated a few times over" }.joined(separator: "\n")
    var frames = [prompt("Question 0", at: "10:00:00"), call("list", "Bash", ["command": "ls -la /tmp"], at: "10:00:01"), returned("list", output, at: "10:00:02"), call("edit", "Edit", ["file_path": "/tmp/a.swift", "old_string": "let a = 1\nlet b = 2", "new_string": "let a = 3\nlet b = 4\nlet c = 5"], at: "10:00:03"), returned("edit", "ok", at: "10:00:04"), said("Answer")]
    if !live { frames.append(finished()) }

    return TranscriptInput(transcript: try transcript(frames), isLive: live)
  }

  /// Clicks each row in turn, drawing the window after each click as the app does.
  func toggle(_ ids: [String], in view: TranscriptView, window: NSWindow) {
    for id in ids {
      view.textView.onToggle(id)
      window.displayIfNeeded()
    }
  }

  /// The space between the end of the text, all of it laid out, and the view's bottom inset, where short text rests.
  func gapUnderText(_ view: TranscriptView) throws -> CGFloat {
    let clip = try scroll(view).contentView
    let layout = try #require(view.textView.textLayoutManager)
    var textEnd = 0.0
    layout.ensureLayout(for: layout.documentRange)
    layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { fragment in
      textEnd = fragment.layoutFragmentFrame.maxY
      return false
    }

    return clip.bounds.maxY - clip.contentInsets.bottom - view.textView.textContainerOrigin.y - textEnd - view.textView.textContainerInset.height
  }

  @Test func shortTextRestsOnTheBottomAsAGroupOpensAgain() throws {
    let view = TranscriptView()
    let window = makeWindow(view)
    view.show(try toolTurn(outputLines: 3, live: false), requests: [], projectName: "Test")
    window.displayIfNeeded()
    // The group opens the second time with both rows open, more text than the view showed while it was closed.
    toggle(["group/list", "list", "edit", "group/list", "group/list"], in: view, window: window)

    #expect(abs(try gapUnderText(view)) < 1)
  }

  @Test func shortTextRestsOnTheBottomAsARunningTurnsGroupCloses() throws {
    let view = TranscriptView()
    let window = makeWindow(view, height: 500)
    view.show(try toolTurn(outputLines: 30, live: true), requests: [], projectName: "Test")
    window.displayIfNeeded()
    // The whole output is taller than the view, and closing its group leaves the layout's usage bounds at that height.
    toggle(["group/list", "list", "list/more", "edit", "group/list"], in: view, window: window)

    #expect(abs(try gapUnderText(view)) < 1)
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
