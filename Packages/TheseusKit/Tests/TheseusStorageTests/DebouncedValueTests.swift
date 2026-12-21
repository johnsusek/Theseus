import Foundation
import Testing
import TheseusStorage

@MainActor
struct DebouncedValueTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "DebouncedValueTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  private var file: StoreFile<[String]> { StoreFile(folder.appending(path: "words.json")) }

  @Test func changesWaitForTheDelayOrAFlush() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let value = DebouncedValue(file, default: [], delay: .milliseconds(50))
    value.change { $0.append("one") }
    value.change { $0.append("two") }
    #expect(value.value == ["one", "two"])
    #expect(try file.read() == nil)

    for _ in 0..<100 {
      if try file.read() != nil { break }

      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(try file.read() == ["one", "two"])

    let later = DebouncedValue(file, default: [], delay: .seconds(60))
    later.change { $0.append("three") }
    await later.flush()
    #expect(try file.read() == ["one", "two", "three"])
  }

  @Test func anUnreadableFileKeepsChangesInMemoryAndIsNotWrittenUntilItReads() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let damaged = Data("not json".utf8)
    try damaged.write(to: file.url)

    let value = DebouncedValue(file, default: [], delay: .milliseconds(10))
    #expect(value.readError != nil)
    value.change { $0.append("unsaved") }
    await value.flush()
    #expect(value.value == ["unsaved"])
    #expect(try Data(contentsOf: file.url) == damaged)

    try file.write(["kept"])
    value.reloadIfUnreadable()
    value.change { $0.append("added") }
    await value.flush()
    #expect(try file.read() == ["kept", "added"])
  }
}
