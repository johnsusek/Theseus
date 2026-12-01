import Foundation
import Testing
@testable import ClaudeEngine

@Suite struct ViewerItemsTests {
  private let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let preview = "mcp__Claude_Browser__preview_start"
  private let showFile = "mcp__theseus__show_file"

  /// A `preview_start` result: the line the page card reads, and the picture of the page.
  private func loaded(_ id: String, _ address: String, _ title: String, picture: String = "cGljdHVyZQ==") -> JSONValue {
    let content: JSONValue = [["type": "text", "text": .string("Loaded \(address) (\(title)).\nThe user sees it in the Viewer.")], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(picture)]]]

    return ["type": "user", "uuid": .string("r-" + id), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content, "is_error": false]]], "parent_tool_use_id": nil]
  }

  private func kept(_ frames: [JSONValue], opened: [OpenedPage] = []) throws -> [ViewerItem] {
    ViewerItems.kept(in: try transcript(frames), opened: opened, folder: folder)
  }

  @Test func pagesAndFilesComeInTheOrderTheyFirstAppeared() throws {
    let frames = [
      prompt("show me"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/", "Dev"),
      call("f1", showFile, ["path": "notes/plan.md"]), returned("f1", "Shown /work/app/notes/plan.md in the Viewer."), finished(),
      prompt("and the report", at: "10:05:00"), call("s1", "SendUserFile", ["files": ["out/chart.png", "/tmp/report.pdf"]]), returned("s1", "Sent."), finished()
    ]
    let turns = try transcript(frames).turns.map(\.id)
    let items = try kept(frames)

    #expect(items.map(\.id) == ["page:localhost:5173", "file:/work/app/notes/plan.md", "file:/work/app/out/chart.png", "file:/tmp/report.pdf"])
    #expect(items.map(\.kind) == [.page, .file, .file, .file])
    #expect(items.map(\.turn) == [turns[0], turns[0], turns[1], turns[1]])
    #expect(items.allSatisfy { $0.source == .conversation })
    #expect(items.map(\.label) == ["Dev", "plan.md", "chart.png", "report.pdf"])
    #expect(items.map(\.place) == ["localhost:5173", "notes", "out", "tmp"])
  }

  @Test func aPageTakesItsPictureFromThePreviewResult() throws {
    let items = try kept([prompt("go"), call("p1", preview, ["url": "example.com"]), loaded("p1", "https://example.com/", "Example")])

    #expect(items[0].picture?.data == Data("picture".utf8))
    #expect(items[0].address == "https://example.com/")
  }

  @Test func aSiteShownAgainKeepsItsPlaceAndFirstTurnAndTakesTheLaterPage() throws {
    let frames = [
      prompt("one"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/", "Home"), call("f1", showFile, ["path": "a.md"]), returned("f1", "Shown."), finished(),
      prompt("two", at: "10:05:00"), call("p2", preview, ["url": "http://LOCALHOST:5173/settings"]), loaded("p2", "http://LOCALHOST:5173/settings", "Settings", picture: "bGF0ZXI="), finished()
    ]
    let first = try transcript(frames).turns[0].id
    let items = try kept(frames)

    #expect(items.map(\.id) == ["page:localhost:5173", "file:/work/app/a.md"])
    #expect(items[0].address == "http://LOCALHOST:5173/settings")
    #expect(items[0].title == "Settings")
    #expect(items[0].turn == first)
    #expect(items[0].picture?.data == Data("later".utf8))
  }

  @Test func pagesMatchByHostAndPort() throws {
    let items = try kept([
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/", "Web"), call("p2", preview, [:]), loaded("p2", "http://localhost:3000/", "API"),
      call("p3", preview, [:]), loaded("p3", "https://example.com/docs", "Docs"), call("p4", preview, [:]), loaded("p4", "http://example.com:8080/", "Other port"),
      call("p5", preview, [:]), loaded("p5", "file:///work/app/site/index.html", "Local")
    ])

    #expect(items.map(\.id) == ["page:localhost:5173", "page:localhost:3000", "page:example.com", "page:example.com:8080", "page:/work/app/site/index.html"])
    #expect(items.map(\.place) == ["localhost:5173", "localhost:3000", "example.com", "example.com:8080", "index.html"])
  }

  @Test func aCallThatFailedOrStillRunsShowsNothing() throws {
    let items = try kept([
      prompt("go"), call("p1", preview, ["name": "dev"]), returned("p1", "dev did not answer on port 5173.", isError: true),
      call("f1", showFile, ["path": "gone.md"]), returned("f1", "No file at /work/app/gone.md.", isError: true), call("f2", showFile, ["path": "soon.md"])
    ])

    #expect(items.isEmpty)
  }

  @Test func theSameFileIsOneItemHoweverItsPathWasWritten() throws {
    let items = try kept([
      prompt("go"), call("f1", showFile, ["path": "docs/../README.md"]), returned("f1", "Shown."), call("s1", "SendUserFile", ["files": ["/work/app/README.md"]]), returned("s1", "Sent.")
    ])

    #expect(items.map(\.id) == ["file:/work/app/README.md"])
    #expect(items[0].address == "/work/app/README.md")
  }

  @Test func aSubagentsCallBelongsToTheTurnOfItsAgent() throws {
    let inner: JSONValue = ["type": "assistant", "uuid": "a-f1", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "f1", "name": .string(showFile), "input": ["path": "found.md"]]]], "parent_tool_use_id": "agent1"]
    let result: JSONValue = ["type": "user", "uuid": "r-f1", "message": ["content": [["type": "tool_result", "tool_use_id": "f1", "content": "Shown.", "is_error": false]]], "parent_tool_use_id": "agent1"]
    let frames = [prompt("one"), finished(), prompt("two", at: "10:05:00"), call("agent1", "Agent", ["prompt": "look"]), inner, result]
    let second = try transcript(frames).turns[1].id

    #expect(try kept(frames).map(\.turn) == [second])
  }

  @Test func anOpenedPageSitsWhereItWasOpened() throws {
    let frames = [
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/", "Web"), call("f1", showFile, ["path": "missing.md"]), returned("f1", "No file.", isError: true),
      call("f2", showFile, ["path": "a.md"]), returned("f2", "Shown.")
    ]
    let opened = [
      OpenedPage(address: "https://later.example/", title: "Later", after: "f1"), OpenedPage(address: "https://first.example/", title: "First", after: nil),
      OpenedPage(address: "https://lost.example/", title: "Lost", after: "a call the transcript dropped"), OpenedPage(address: "https://docs.example/a", title: "Docs", after: "p1")
    ]
    let items = try kept(frames, opened: opened)

    #expect(items.map(\.id) == ["page:first.example", "page:localhost:5173", "page:docs.example", "page:later.example", "file:/work/app/a.md", "page:lost.example"])
    #expect(items.map(\.source) == [.user, .conversation, .user, .user, .conversation, .user])
    #expect(items[0].turn == nil)
    #expect(items[2].label == "Docs")
  }

  @Test func aPageTheConversationAlsoShowedIsTheConversations() throws {
    let frames = [prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/", "Web")]
    let turn = try transcript(frames).turns[0].id
    let items = try kept(frames, opened: [OpenedPage(address: "http://localhost:5173/admin", title: "Admin", after: nil)])

    #expect(items.map(\.id) == ["page:localhost:5173"])
    #expect(items[0].source == .conversation)
    #expect(items[0].turn == turn)
    #expect(items[0].address == "http://localhost:5173/")
  }

  @Test func aPageOpenedNowGoesAfterTheLastCallThatCouldShowSomething() throws {
    let transcript = try transcript([prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/", "Web"), call("b1", "Bash", ["command": "ls"]), returned("b1", "ok"), call("f1", showFile, ["path": "a.md"])])

    #expect(ViewerItems.lastAnchor(in: transcript) == "f1")
    #expect(ViewerItems.lastAnchor(in: Transcript()) == nil)
  }

  @Test func aBlankPageHasNoSite() {
    #expect(ViewerItems.pageId(URL(string: "about:blank")!) == nil)
    #expect(ViewerItems.pageId(URL(string: "https://Example.com:8443/a?b#c")!) == "page:example.com:8443")
    #expect(ViewerItems.fileId(URL(filePath: "/work/app/docs/../a.md")) == "file:/work/app/a.md")
  }

  // MARK: The list

  private func page(_ site: String, title: String = "", source: ViewerItem.Source = .conversation) -> ViewerItem {
    ViewerItem(id: "page:\(site)", kind: .page, source: source, address: "http://\(site)/", title: title)
  }

  private func file(_ path: String, source: ViewerItem.Source = .conversation) -> ViewerItem {
    ViewerItem(id: "file:\(path)", kind: .file, source: source, address: path)
  }

  @Test func theListNeverReorders() {
    let current = [page("b.test", source: .passing), file("/a.md"), page("a.test")]
    let listed = ViewerItems.listed(current, kept: [page("a.test", title: "A"), page("c.test"), file("/a.md")], passing: [page("b.test", source: .passing), file("/browsed.md", source: .passing)])

    #expect(listed.map(\.id) == ["page:b.test", "file:/a.md", "page:a.test", "page:c.test", "file:/browsed.md"])
    #expect(listed[2].title == "A")
  }

  @Test func whatIsNoLongerKeptOrPassingLeavesTheList() {
    let current = [page("a.test"), page("gone.test", source: .passing), file("/old.md", source: .passing), file("/a.md")]
    let listed = ViewerItems.listed(current, kept: [page("a.test"), file("/a.md")], passing: [file("/new.md", source: .passing)])

    #expect(listed.map(\.id) == ["page:a.test", "file:/a.md", "file:/new.md"])
  }

  @Test func aKeptItemWinsOverAPassingOneAndKeepsItsPlace() {
    let current = [page("a.test"), page("live.test", source: .passing), file("/a.md")]
    let listed = ViewerItems.listed(current, kept: [page("a.test"), file("/a.md"), page("live.test", title: "Kept")], passing: [page("live.test", source: .passing)])

    #expect(listed.map(\.id) == ["page:a.test", "page:live.test", "file:/a.md"])
    #expect(listed[1].source == .conversation)
    #expect(listed[1].title == "Kept")
  }

  @Test func theSelectionMovesToTheNeighborOfAnItemThatLeft() {
    let old = [page("a.test"), page("b.test"), page("c.test")]

    #expect(ViewerItems.neighbor(of: "page:b.test", in: old, now: [old[0], old[2]]) == "page:c.test")
    #expect(ViewerItems.neighbor(of: "page:c.test", in: old, now: [old[0], old[1]]) == "page:b.test")
    #expect(ViewerItems.neighbor(of: "page:a.test", in: old, now: []) == nil)
    #expect(ViewerItems.neighbor(of: "page:unknown", in: old, now: old) == "page:c.test")
  }
}
