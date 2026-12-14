import Foundation
import Testing
import TheseusCore

@MainActor
struct AttachedPathsTests {
  @Test func onlySentPromptsWithFilesAreKeptAcrossLaunches() {
    let directory = FileManager.default.temporaryDirectory.appending(path: "AttachedPathsTests-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }

    let store = AttachedPaths(directory: directory)
    store.record(["Sources/A.swift", "/tmp/My notes.txt"], for: "sent")
    store.record(["B.swift"], for: "unsent")
    store.record([], for: "unsent")
    store.record([], for: "typed")

    #expect(AttachedPaths(directory: directory).all == ["sent": ["Sources/A.swift", "/tmp/My notes.txt"]])
  }
}
