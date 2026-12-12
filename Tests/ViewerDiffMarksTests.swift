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
}
