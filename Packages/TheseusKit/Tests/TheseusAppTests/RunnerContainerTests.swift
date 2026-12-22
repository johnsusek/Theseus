import Darwin
import Foundation
import Testing
@testable import TheseusApp

@Suite struct RunnerContainerTests {
  /// A throwaway container: `Data` as the runner's home beside a folder an applet's link could point at.
  private func makeContainer() throws -> (root: URL, home: URL, elsewhere: URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: "RunnerContainerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let home = root.appending(path: "Data", directoryHint: .isDirectory)
    let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: home.appending(path: "Library/Preferences"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try Data("kept".utf8).write(to: elsewhere.appending(path: "file"))
    return (root, home, elsewhere)
  }

  private func link(_ name: String, in home: URL, to target: String) throws {
    try FileManager.default.createSymbolicLink(atPath: home.appending(path: name).path, withDestinationPath: target)
  }

  private func exists(_ name: String, in home: URL) -> Bool {
    var info = stat()
    return lstat(home.appending(path: name).path, &info) == 0
  }

  @Test func keepsMacOSLinksAndRemovesEveryOtherLink() throws {
    let (root, home, elsewhere) = try makeContainer()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    try link("Desktop", in: home, to: "../../../../Desktop")
    try link("Pictures", in: home, to: "../../../../Pictures")
    try link("Documents", in: home, to: elsewhere.path)
    try link("Music", in: home, to: "../../../../Movies")
    try link("tmp", in: home, to: elsewhere.path)
    try link(".CFUserTextEncoding", in: home, to: "../../../../.CFUserTextEncoding")
    try Data().write(to: home.appending(path: "notes.txt"))

    #expect(try RunnerContainer.repair(home) == [".CFUserTextEncoding", "Documents", "Music", "tmp"])
    #expect(exists("Desktop", in: home))
    #expect(exists("Pictures", in: home))
    #expect(exists("Library", in: home))
    #expect(exists("notes.txt", in: home))
    #expect(!exists("Documents", in: home))
    #expect(!exists("tmp", in: home))
    #expect(FileManager.default.fileExists(atPath: elsewhere.appending(path: "file").path))
    #expect(try RunnerContainer.repair(home).isEmpty)
  }

  @Test func removesALockedLink() throws {
    let (root, home, elsewhere) = try makeContainer()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    try link("Documents", in: home, to: elsewhere.path)
    #expect(lchflags(home.appending(path: "Documents").path, UInt32(UF_IMMUTABLE)) == 0)

    #expect(try RunnerContainer.repair(home) == ["Documents"])
    #expect(!exists("Documents", in: home))
  }

  @Test func leavesAHomeMacOSHasNotMadeAlone() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "RunnerContainerTests-\(UUID().uuidString)/Data", directoryHint: .isDirectory)

    #expect(try RunnerContainer.repair(home).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: home.path))
  }

  @Test func eachSlotHasItsOwnHome() {
    #expect(RunnerContainer.home(of: "net.johnsolo.Theseus.runner.3").path == URL.homeDirectory.path + "/Library/Containers/net.johnsolo.Theseus.runner.3/Data")
  }
}
