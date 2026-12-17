import Foundation
import Testing
@testable import TheseusCore

struct ItemIdentityTests {
  @Test func replacementsAtTheSamePathDiffer() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "identity-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
    let elsewhere = folder.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)

    let file = folder.appending(path: "copy.txt")
    try Data("one".utf8).write(to: file)
    let original = try #require(ItemIdentity(file))
    try FileManager.default.moveItem(at: file, to: elsewhere.appending(path: "copy.txt"))
    #expect(ItemIdentity(elsewhere.appending(path: "copy.txt")) == original)
    #expect(ItemIdentity(file) == nil)
    try Data("two".utf8).write(to: file)
    #expect(ItemIdentity(file) != original)

    let subfolder = folder.appending(path: "Untitled Folder")
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
    let made = try #require(ItemIdentity(subfolder))
    try FileManager.default.moveItem(at: subfolder, to: elsewhere.appending(path: "moved"))
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
    try Data("kept".utf8).write(to: subfolder.appending(path: "inside.txt"))
    #expect(ItemIdentity(subfolder) != made)
  }
}
