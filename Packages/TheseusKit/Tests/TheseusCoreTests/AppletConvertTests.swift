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

  @Test func thePromptHoldsTheInstructionMaterialAndData() throws {
    let prompt = try AppletConvert.prompt(instruction: "Add these.", material: [.init(name: "soup.txt", text: "Soup: water, salt")], data: current)

    #expect(prompt.contains("Add these."))
    #expect(prompt.contains("--- soup.txt ---\nSoup: water, salt"))
    #expect(prompt.contains("--- recipes.json ---\n[]"))
    let refusal = #expect(throws: ToolFailure.self) { try AppletConvert.prompt(instruction: String(repeating: "x", count: AppletConvert.promptLimit + 1), material: [], data: [:]) }
    #expect(refusal?.localizedDescription == "The files, text and the applet's data come to more than 400000 bytes.")
  }

  @Test func thePromptLimitCountsBytesNotCharacters() {
    let stacked = "e" + String(repeating: "\u{0301}", count: 1_000)
    let instruction = String(repeating: stacked, count: 250)

    #expect(instruction.count == 250)
    #expect(throws: ToolFailure.self) { try AppletConvert.prompt(instruction: instruction, material: [], data: [:]) }
  }
}
