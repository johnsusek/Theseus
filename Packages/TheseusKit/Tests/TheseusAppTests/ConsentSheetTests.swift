import Foundation
import Testing
import TheseusCore
@testable import TheseusApp

@MainActor
struct ConsentSheetTests {
  @Test func insertNamesBothPartiesAndPreviewsTheEntireText() throws {
    let text = "First line\n" + String(repeating: "a", count: 12_000) + "\nLast line"
    let sheet = try #require(try ConsentSheet(request: .insertIntoPrompt(text), applet: "Chores", conversation: "Weekend plans"))

    #expect(sheet.message.contains("Chores"))
    #expect(sheet.message.contains("Weekend plans"))
    #expect(sheet.preview == text)
    #expect(sheet.confirm == "Insert")
  }

  @Test func copyAndOpenRequireSeparateDecisions() throws {
    let url = try #require(URL(string: "https://example.com/path?query=1#section"))
    let open = try #require(try ConsentSheet(request: .open(url), applet: "Chores", conversation: nil))
    let copy = try #require(try ConsentSheet(request: .copy(url.absoluteString), applet: "Chores", conversation: nil))

    #expect(open.preview == url.absoluteString)
    #expect(copy.preview == open.preview)
    #expect(open.message.contains("Chores") && copy.message.contains("Chores"))
    #expect(open.confirm == "Open")
    #expect(copy.confirm == "Copy")
  }

  @Test func sendPreviewsTheTextWithoutAConversation() throws {
    let sheet = try #require(try ConsentSheet(request: .sendToClaude("Renew passport"), applet: "Chores", conversation: nil))

    #expect(sheet.message.contains("Chores"))
    #expect(sheet.preview == "Renew passport")
    #expect(sheet.confirm == "Send")
  }

  @Test func invalidRequestsNeverReachTheSheet() throws {
    let url = try #require(URL(string: "file:///tmp/sample"))
    let tooLong = String(repeating: "a", count: (64 << 10) + 1)

    for request in [ContextRequest.open(url), .insertIntoPrompt(" "), .insertIntoPrompt(tooLong), .copy(tooLong), .sendToClaude(" "), .sendToClaude(tooLong)] {
      #expect(throws: ToolFailure.self) { try ConsentSheet(request: request, applet: "Chores", conversation: "Weekend plans") }
    }

    #expect(throws: ToolFailure.self) { try ConsentSheet(request: .insertIntoPrompt("hello"), applet: "Chores", conversation: nil) }
    #expect(try ConsentSheet(request: .openTab("list"), applet: "Chores", conversation: nil) == nil)
  }
}
