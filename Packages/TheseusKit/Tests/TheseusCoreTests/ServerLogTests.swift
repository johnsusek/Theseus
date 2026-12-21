import Foundation
import Testing
@testable import TheseusCore

struct ServerLogTests {
  private func scratch() -> URL { FileManager.default.temporaryDirectory.appending(path: "ServerLogTests-\(UUID().uuidString)") }

  @Test func readsAndFiltersOnlyTheTail() async throws {
    let file = scratch()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: file) } }

    try Data("error too old\n".utf8).write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seek(toOffset: 16 * 1024 * 1024)
    try handle.write(contentsOf: Data("\nready\n\u{1B}[31merror latest\u{1B}[0m\n".utf8))
    try handle.close()

    #expect(await ServerLog(file).tail(lines: 10, onlyErrors: true, search: nil) == "error latest")
    #expect(await ServerLog(file).tail(lines: 10, onlyErrors: false, search: "too old") == "(no matching output)")
    #expect(await ServerLog(scratch()).tail(lines: 10, onlyErrors: false, search: nil) == "(no output yet)")
  }

  @Test func aFailureFollowsTheHeaderAndTheOutput() async throws {
    let log = ServerLog(scratch())
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: log.file) } }

    try log.begin("$ npm run dev", name: "web", started: .now, in: URL(filePath: "/tmp/site"))
    let output = try FileHandle(forWritingTo: log.file)
    _ = try output.seekToEnd()
    try output.write(contentsOf: Data("listening\n".utf8))
    try output.close()
    log.append(failure: "web quit")

    let text = try String(contentsOf: log.file, encoding: .utf8)
    #expect(text.hasPrefix("$ npm run dev\n# web, started "))
    #expect(text.hasSuffix("\n# in /tmp/site\n\nlistening\n\n# web quit\n"))
  }

  @Test func aFailureWithNothingRunMakesTheFile() async throws {
    let log = ServerLog(scratch())
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: log.file) } }

    log.append(failure: "npm not found")

    #expect(await log.tail(lines: 5, onlyErrors: false, search: nil) == "# npm not found")
  }

  @Test func followsTheAddressPrintedPastTheHeader() async throws {
    let log = ServerLog(scratch())
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: log.file) } }
    let configured = try #require(URL(string: "http://localhost:3000/app"))

    try log.begin("$ vite --open http://localhost:4000", name: "web", started: .now, in: URL(filePath: "/tmp"))
    #expect(await log.printedAddress(at: configured) == nil)

    let output = try FileHandle(forWritingTo: log.file)
    _ = try output.seekToEnd()
    try output.write(contentsOf: Data("  \u{1B}[32mLocal:\u{1B}[0m http://127.0.0.1:\u{1B}[1m5174\u{1B}[0m/\n".utf8))
    try output.close()

    #expect(await log.printedAddress(at: configured)?.absoluteString == "http://localhost:5174/app")
    #expect(await ServerLog(scratch()).printedAddress(at: configured) == nil)
  }

  @Test func removesOnlyTheLogsOfGoneRuns() throws {
    let folder = scratch()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let ended = Process()
    ended.executableURL = URL(filePath: "/usr/bin/true")
    try ended.run()
    ended.waitUntilExit()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let names = ["\(ended.processIdentifier)-1.log", "\(getpid())-1.log", "notes.txt"]

    for name in names { try Data().write(to: folder.appending(path: name)) }

    ServerLog.removeLeftovers(in: folder)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == names.dropFirst().sorted())
    ServerLog.removeLeftovers(in: scratch())
  }
}
