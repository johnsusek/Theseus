import Foundation
import Testing
import TheseusCore

struct ViewerDiffMarksTests {
  @Test func linesAreMarkedAddedChangedOrBesideADeletion() {
    let base = "one\ntwo\nthree\nfour\nfive"
    let text = "one\nTWO\nthree\nnew\nfour"
    let marks = lineChanges(of: text, from: base).map { "\($0.range.location):\($0.change)" }

    #expect(marks == ["4:changed", "14:added", "18:deleted"])
  }

  @Test func untrackedFilesAreAllAdded() {
    #expect(lineChanges(of: "a\nb", from: "").map(\.change) == [.added, .added])
  }

  @Test func largeRewriteMarksItsSpan() {
    let base = "header\r\n" + (0..<16_000).map { "old\($0)\r\n" }.joined() + "footer"
    let text = "header\r\n" + (0..<16_000).map { "new\($0)\r\n" }.joined() + "footer"
    let marks = lineChanges(of: text, from: base)
    #expect(marks.count == 16_000)
    #expect(marks.first?.range == NSRange(location: 8, length: 4))
    #expect(marks.allSatisfy { $0.change == .changed })
  }
}
