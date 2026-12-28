import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletConvertTests {
  let current = ["recipes.json": Data("[]".utf8), "settings.json": Data("{\"units\":\"metric\"}".utf8)]

  @Test func aReplyNamingExistingFilesGivesTheirContents() throws {
    let changed = try AppletConvert.changes(from: "{\"recipes.json\": [{\"name\": \"Soup\"}]}", current: current, fileLimit: 1 << 20, folderLimit: 10 << 20)
    let recipes = try JSONSerialization.jsonObject(with: try #require(changed["recipes.json"])) as? [[String: String]]

    #expect(changed.keys.sorted() == ["recipes.json"])
    #expect(recipes == [["name": "Soup"]])
  }

  @Test func aFencedReplyIsRead() throws {
    let changed = try AppletConvert.changes(from: "```json\n{\"settings.json\": {\"units\": \"imperial\"}}\n```", current: current, fileLimit: 1 << 20, folderLimit: 10 << 20)

    #expect(changed.keys.sorted() == ["settings.json"])
  }

  @Test(arguments: [
    ("Here are your recipes!", AppletConvert.Refusal.notObject),
    ("[1, 2]", .notObject),
    ("{}", .empty),
    ("{\"secrets.json\": []}", .unknownFile),
    ("{\"../escape.json\": []}", .unknownFile),
    ("{\"recipes.json\": \"[{\\\"name\\\": \\\"Soup\\\"}]\"}", .wrongShape),
    ("{\"recipes.json\": {\"items\": []}}", .wrongShape),
    ("{\"settings.json\": []}", .wrongShape),
  ])
  func badRepliesAreRefused(_ reply: String, _ refusal: AppletConvert.Refusal) {
    #expect(throws: refusal) { try AppletConvert.changes(from: reply, current: current, fileLimit: 1 << 20, folderLimit: 10 << 20) }
  }

  @Test func filesPastTheLimitsAreRefused() {
    let big = "{\"recipes.json\": [\"\(String(repeating: "x", count: 200))\"]}"

    #expect(throws: AppletConvert.Refusal.tooLarge) { try AppletConvert.changes(from: big, current: current, fileLimit: 100, folderLimit: 10 << 20) }
    #expect(throws: AppletConvert.Refusal.tooLarge) { try AppletConvert.changes(from: big, current: current, fileLimit: 1 << 20, folderLimit: 150) }
  }

  @Test func thePromptCountsFileNamesDataAndTextAtTheByteBoundary() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let soup = folder.appending(path: "soup.txt")
    let bread = folder.appending(path: "bread.txt")
    try Data("Soup: water, salt".utf8).write(to: soup)
    try Data().write(to: bread)

    func convert() async throws -> String {
      try await AppletConvert.prompt(instruction: "Add these.", files: [soup, bread], text: "extra", data: current)
    }

    let prompt = try await convert()
    #expect(prompt.contains("Add these."))
    #expect(prompt.contains("--- soup.txt ---\nSoup: water, salt\n--- bread.txt ---\n\n--- text ---\nextra\n"))
    #expect(prompt.contains("--- recipes.json ---\n[]"))

    let available = AppletConvert.promptLimit - prompt.utf8.count
    try Data(repeating: 65, count: available).write(to: bread)
    #expect(try await convert().utf8.count == AppletConvert.promptLimit)

    try Data(repeating: 65, count: available + 1).write(to: bread)
    let refusal = await #expect(throws: ToolFailure.self) { try await convert() }
    #expect(refusal?.localizedDescription == "The files, text and the applet's data come to more than 400000 bytes.")

    try Data([0xff]).write(to: bread)
    await #expect(throws: ToolFailure.self) { try await convert() }
  }

  @Test func thePromptLimitCountsBytesNotCharacters() async {
    let stacked = "e" + String(repeating: "\u{0301}", count: 1_000)
    let instruction = String(repeating: stacked, count: 250)

    #expect(instruction.count == 250)
    await #expect(throws: ToolFailure.self) { try await AppletConvert.prompt(instruction: instruction, files: [], text: "", data: [:]) }
  }
}
