import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct AttachedPathsTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: "AttachedPathsTests-\(UUID().uuidString)")

  @Test func onlySentPromptsWithFilesAreKeptAcrossLaunches() {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }

    let store = AttachedPaths(directory: directory)
    store.record(["Sources/A.swift", "/tmp/My notes.txt"], for: "sent", in: "first")
    store.record(["B.swift"], for: "unsent", in: "first")
    store.remove("unsent")
    store.record([], for: "typed", in: "second")

    let reloaded = AttachedPaths(directory: directory)
    #expect(reloaded.byPrompt == ["sent": ["Sources/A.swift", "/tmp/My notes.txt"]])
    #expect(reloaded.sessionIds == ["first"])
  }

  @Test func forgettingASessionDropsOnlyItsPrompts() {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }

    let store = AttachedPaths(directory: directory)
    store.record(["A.swift"], for: "one", in: "first")
    store.record(["B.swift"], for: "two", in: "second")
    store.forget(["first"])

    #expect(store.byPrompt == ["two": ["B.swift"]])
    #expect(AttachedPaths(directory: directory).byPrompt == ["two": ["B.swift"]])
  }

  @Test func aForkKeepsItsCarriedPromptsOnceItsSourceIsForgotten() {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }

    let store = AttachedPaths(directory: directory)
    store.record(["A.swift"], for: "one", in: "source")
    store.copy(from: "source", to: "fork")
    store.copy(from: "missing", to: "other")
    store.forget(["source"])

    #expect(store.sessionIds == ["fork"])
    #expect(AttachedPaths(directory: directory).byPrompt == ["one": ["A.swift"]])
  }
}
