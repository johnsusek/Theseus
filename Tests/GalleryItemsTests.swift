import Foundation
import Testing
@testable import ClaudeEngine

@Suite struct GalleryItemsTests {
  private let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let preview = "mcp__Claude_Browser__preview_start"
  private let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "aW1hZ2U="]]

  /// A result holding text and an image, as Read returns a picture.
  private func pictured(_ id: String) -> JSONValue {
    let content: JSONValue = [["type": "text", "text": "Read."], image]

    return ["type": "user", "uuid": .string("r-" + id), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content, "is_error": false]]], "parent_tool_use_id": nil, "tool_use_result": ["content": content]]
  }

  private func loaded(_ id: String, _ address: String) -> JSONValue {
    let content: JSONValue = [["type": "text", "text": "Shown."], image]

    return ["type": "user", "uuid": .string("r-" + id), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content, "is_error": false]]], "parent_tool_use_id": nil, "tool_use_result": ["content": content, "_meta": [pageAddressKey: .string(address)]]]
  }

  private func collect(_ frames: [JSONValue]) throws -> [GalleryItem] {
    let transcript = try transcript(frames)

    return GalleryItems.collect(in: transcript, kept: ViewerItems.kept(in: transcript, opened: [], folder: folder), folder: folder)
  }

  @Test func itemsComeInConversationOrderWithTheirSources() throws {
    let attached: JSONValue = ["type": "user", "isReplay": true, "uuid": "u-1", "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": [["type": "text", "text": "look"], image]], "parent_tool_use_id": nil]
    let frames = [
      attached, call("r1", "Read", ["file_path": "/tmp/shot.png"]), pictured("r1"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/"),
      call("f1", ViewerItems.showFileToolName, ["path": "notes/plan.md"]), returned("f1", "Shown."), call("s1", "SendUserFile", ["files": ["out/chart.png", "out/report.pdf"]]), returned("s1", "Sent."), finished()
    ]
    let turn = try transcript(frames).turns[0].id
    let items = try collect(frames)

    #expect(items.map(\.id) == ["\(turn)/prompt/1", "r1/1", "page:localhost:5173", "file:/work/app/notes/plan.md", "file:/work/app/out/chart.png", "file:/work/app/out/report.pdf"])
    #expect(items.map(\.source) == [.attached, .toolResult, .previewed, .shown, .sent, .sent])
    #expect(items.map(\.kind) == [.image, .image, .page, .file, .image, .file])
    #expect(items[1].name == "shot.png")
    #expect(items.map(\.anchors) == [["\(turn)/prompt"], ["r1"], ["p1/page", "p1"], ["f1"], ["s1/0", "s1"], ["s1/1", "s1"]])
  }

  @Test func aFileShownTwiceIsCollectedWhereItFirstShowed() throws {
    let items = try collect([
      prompt("go"), call("f1", ViewerItems.showFileToolName, ["path": "a.md"]), returned("f1", "Shown."), call("r1", "Read", ["file_path": "/tmp/b.png"]), pictured("r1"),
      call("f2", ViewerItems.showFileToolName, ["path": "a.md"]), returned("f2", "Shown.")
    ])

    #expect(items.map(\.id) == ["file:/work/app/a.md", "r1/1"])
    #expect(items[0].call == "f1")
  }
}
