import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct FavoritePromptsTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "favorites-\(UUID().uuidString)")

  func cleanUp() {
    #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func toggleAddsInOrderThenRemoves() throws {
    defer { cleanUp() }

    let favorites = FavoritePrompts(directory: folder)
    try favorites.toggle("Fix the build")
    try favorites.toggle("Write the tests")
    #expect(favorites.all.map(\.text) == ["Fix the build", "Write the tests"])
    #expect(favorites.contains("Fix the build"))

    try favorites.toggle("Fix the build")
    #expect(favorites.all.map(\.text) == ["Write the tests"])
    #expect(!favorites.contains("Fix the build"))
  }

  @Test func textsMatchAfterTrimming() throws {
    defer { cleanUp() }

    let favorites = FavoritePrompts(directory: folder)
    try favorites.toggle("  Fix the build\n")
    #expect(favorites.contains("Fix the build"))
    #expect(!favorites.contains("Fix the builds"))
    #expect(favorites.all.first?.text == "  Fix the build\n")

    try favorites.toggle("Fix the build")
    #expect(favorites.all.isEmpty)

    try favorites.toggle("   ")
    #expect(favorites.all.isEmpty)
  }

  @Test func titleIsTheNameOrTheFirstLineThatIsNotBlank() throws {
    defer { cleanUp() }

    let favorites = FavoritePrompts(directory: folder)
    try favorites.toggle("\n   \n  Review the diff  \nthen commit")
    let id = try #require(favorites.all.first?.id)
    #expect(favorites.all.first?.title == "Review the diff")

    try favorites.rename(id, to: "  Review  ")
    #expect(favorites.all.first?.name == "Review")
    #expect(favorites.all.first?.title == "Review")

    try favorites.rename(id, to: "   ")
    #expect(favorites.all.first?.name == nil)
    #expect(favorites.all.first?.title == "Review the diff")
  }

  @Test func renameAndRemoveById() throws {
    defer { cleanUp() }

    let favorites = FavoritePrompts(directory: folder)
    try favorites.toggle("One")
    try favorites.toggle("Two")
    let ids = favorites.all.map(\.id)

    try favorites.rename(UUID(), to: "Nobody")
    try favorites.remove(UUID())
    #expect(favorites.all.map(\.title) == ["One", "Two"])

    try favorites.rename(ids[1], to: "Second")
    try favorites.remove(ids[0])
    #expect(favorites.all.map(\.title) == ["Second"])
  }

  @Test func theListReadsBackInANewStore() throws {
    defer { cleanUp() }

    let favorites = FavoritePrompts(directory: folder)
    try favorites.toggle("One")
    try favorites.toggle("Two")
    try favorites.rename(try #require(favorites.all.last?.id), to: "Second")

    let reloaded = FavoritePrompts(directory: folder)
    #expect(reloaded.all == favorites.all)
    #expect(reloaded.readError == nil)
  }

  @Test func anUnreadableFileGivesNoFavoritesAndRefusesSaves() throws {
    defer { cleanUp() }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "favorite-prompts.json")
    let damaged = Data("damaged".utf8)
    try damaged.write(to: file)

    let favorites = FavoritePrompts(directory: folder)
    #expect(favorites.all.isEmpty)
    #expect(favorites.readError != nil)
    #expect(favorites.url == file)
    #expect(throws: (any Error).self) { try favorites.toggle("One") }
    #expect(favorites.all.isEmpty)
    #expect(try Data(contentsOf: file) == damaged)
  }
}
