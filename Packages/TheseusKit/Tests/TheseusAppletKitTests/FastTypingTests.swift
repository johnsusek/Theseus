import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import TheseusCore
@_spi(Host) import TheseusAppletKit

private struct Entry: AppletRecord, Equatable {
  var id = ""
  var text = ""
}

/// Theseus as the kit sees it: each save waits a few milliseconds, as the runner's round trip does, then the change comes back.
@MainActor
private final class SlowHost: AppletHost {
  var disk: [String: Data] = [:]
  weak var data: AppletData?
  var delays: [Int] = []
  private var revision = 0

  func log(_ line: String) {}

  func keepDrafts(_ drafts: Data) {}

  func request(_ request: ContextRequest) async throws -> Data { Data() }

  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws {
    try await Task.sleep(for: .milliseconds(nextDelay()))
    try save(name, data, expected)
  }

  func remove(_ name: String, replacing expected: Data?) async throws {
    try await Task.sleep(for: .milliseconds(nextDelay()))
    try save(name, nil, expected)
  }

  private func nextDelay() -> Int {
    guard !delays.isEmpty else { return 3 }

    return delays.removeFirst()
  }

  private func save(_ name: String, _ body: Data?, _ expected: Data?) throws {
    guard disk[name] == expected else { throw CocoaError(.fileWriteUnknown) }

    disk[name] = body
    revision += 1
    data?.setFileChanges([name: body], failures: [:], listingFailure: nil, revision: revision)
  }
}

/// A TextEditor bound to the text of the record `a`, as an applet binds one.
private struct EntryEditor: View {
  let data: AppletData

  var body: some View {
    TextEditor(text: Binding(get: { data.record("a", in: "entries", as: Entry.self).text }, set: { text in
      var entry = data.record("a", in: "entries", as: Entry.self)

      entry.text = text
      data.setRecord(entry, in: "entries")
    }))
  }
}

@MainActor
private func findTextView(in view: NSView?) -> NSTextView? {
  guard let view else { return nil }
  if let textView = view as? NSTextView { return textView }

  for subview in view.subviews {
    if let found = findTextView(in: subview) { return found }
  }

  return nil
}

@MainActor
@Suite struct FastTypingTests {
  private func make() -> (AppletData, SlowHost) {
    let host = SlowHost()
    let data = AppletData(host: host)

    host.data = data
    host.disk = ["entries/a.json": Data(#"{"text":""}"#.utf8)]
    data.setFiles(host.disk, failures: [:], listingFailure: nil, revision: 0)
    return (data, host)
  }

  private func text(_ data: AppletData) -> String {
    data.record("a", in: "entries", as: Entry.self).text
  }

  @Test func aReadMadeWhileAnEditIsChangingDoesNotStickAsTheValue() throws {
    let (data, _) = make()
    var entry = Entry(id: "a", text: "l")

    data.setRecord(entry, in: "entries")
    withObservationTracking {
      _ = text(data)
    } onChange: {
      MainActor.assumeIsolated { _ = text(data) }
    }

    entry.text = "li"
    data.setRecord(entry, in: "entries")
    #expect(text(data) == "li")
  }

  @Test func aTextEditorKeepsEveryKeystrokeWhileSavesAreInFlight() async throws {
    let (data, host) = make()
    let sentence = "line two and then a longer run of words to type quickly"
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)

    host.delays = (0..<200).map { ($0 * 7) % 5 }
    window.contentView = NSHostingView(rootView: EntryEditor(data: data))
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(300))

    var typed = ""

    for character in sentence {
      typed.append(character)

      let textView = try #require(findTextView(in: window.contentView))
      let end = NSRange(location: textView.string.utf16.count, length: 0)

      textView.textStorage?.replaceCharacters(in: end, with: String(character))
      textView.didChangeText()
      #expect(text(data) == typed)
      try await Task.sleep(for: .milliseconds(1))
      #expect(text(data) == typed)
    }

    for _ in 0..<2000 where !data.unsaved.isEmpty { try await Task.sleep(for: .milliseconds(1)) }

    #expect(data.unsaved.isEmpty)
    #expect(try JSONDecoder().decode(Entry.self, from: host.disk["entries/a.json"] ?? Data()).text == typed)
  }
}
