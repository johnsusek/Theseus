import Foundation
import Testing
@testable import TheseusCore
import UniformTypeIdentifiers

@Suite struct PickedFileTests {
  /// Runs `body` in a folder of its own, removed afterwards.
  private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    do {
      try await body(folder)
    } catch {
      try FileManager.default.removeItem(at: folder)
      throw error
    }

    try FileManager.default.removeItem(at: folder)
  }

  private func write(_ name: String, _ count: Int, in folder: URL) throws -> URL {
    let file = folder.appending(path: name)
    try Data(repeating: 7, count: count).write(to: file)
    return file
  }

  @Test func filesReadWithTheirNameTypeAndBytes() async throws {
    try await withFolder { folder in
      let files = try await PickedFile.read([write("a.png", 3, in: folder), write("empty.pdf", 0, in: folder)])

      #expect(files.map(\.name) == ["a.png", "empty.pdf"])
      #expect(files.map(\.type) == [.png, .pdf])
      #expect(files.map(\.data.count) == [3, 0])
    }
  }

  @Test func theLimitHoldsForAllFilesTogether() async throws {
    #expect(PickedFile.limit == 32 << 20)

    try await withFolder { folder in
      let files = [try write("a.txt", 6, in: folder), try write("b.txt", 4, in: folder)]

      #expect(try await PickedFile.read(files, limit: 10).count == 2)
      await #expect(throws: ToolFailure.self) { try await PickedFile.read(files, limit: 9) }
    }
  }

  @Test func foldersAndLinksAreRefused() async throws {
    try await withFolder { folder in
      let link = folder.appending(path: "photo.png")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: write("secret.txt", 4, in: folder))

      await #expect(throws: ToolFailure.self) { try await PickedFile.read([folder]) }
      await #expect(throws: ToolFailure.self) { try await PickedFile.read([link]) }
    }
  }

  @Test func filesRoundTripAsRawBytes() async throws {
    let file = PickedFile(name: "a.png", type: .png, data: Data(repeating: 7, count: 64 << 10))
    let encoded = try await PickedFile.encode([file])
    let decoded = try await PickedFile.decode(encoded)

    #expect(encoded.count < file.data.count + 1_024)
    #expect(decoded.map(\.data) == [file.data])
    #expect(decoded.map(\.type) == [.png])

    guard case .drop(_, let x, _, let files) = try RunnerCall(message: RunnerCall.drop(scene: "s", x: 1.5, y: 2, files: [file]).message()) else { Issue.record("drop did not round-trip"); return }

    #expect(x == 1.5)
    #expect(files.map(\.data) == [file.data])
  }

  @Test func aRequestNeedsAnInteractionOfItsOwnWithinASecond() {
    var gate = AppletInputGate()
    let now = ContinuousClock.now

    let untouched = gate.take(window: "a", at: now)
    gate.note(window: "a", at: now)
    let otherWindow = gate.take(window: "b", at: now)
    let first = gate.take(window: "a", at: now + .seconds(1))
    let second = gate.take(window: "a", at: now + .seconds(1))
    gate.note(window: "a", at: now)
    let late = gate.take(window: "a", at: now + .milliseconds(1_001))

    #expect(first)
    #expect(!untouched && !otherWindow && !second && !late)
    #expect(ContextRequest.pickFiles(types: [], multiple: false).needsInput)
    #expect(!ContextRequest.ask("a").needsInput)
  }
}
