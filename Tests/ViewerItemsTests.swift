import Foundation
import Testing
@testable import ClaudeEngine

@Suite struct ViewerItemsTests {
  private let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let preview = "mcp__Claude_Browser__preview_start"
  private let showFile = "mcp__theseus__show_file"

  /// A `preview_start` result as a live frame carries it: the picture of the page, and the address it loaded in the result's `_meta`.
  private func loaded(_ id: String, _ address: String, picture: String = "cGljdHVyZQ==") -> JSONValue {
    let content: JSONValue = [["type": "text", "text": "The user sees it in the Viewer."], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(picture)]]]

    return ["type": "user", "uuid": .string("r-" + id), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content, "is_error": false]]], "parent_tool_use_id": nil, "tool_use_result": ["content": content, "_meta": [pageAddressKey: .string(address)]]]
  }

  private func kept(_ frames: [JSONValue], opened: [OpenedPage] = []) throws -> [ViewerItem] {
    ViewerItems.kept(in: try transcript(frames), opened: opened, folder: folder)
  }

  @Test func pagesAndFilesComeInTheOrderTheyFirstAppeared() throws {
    let frames = [
      prompt("show me"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/"),
      call("f1", showFile, ["path": "notes/plan.md"]), returned("f1", "Shown /work/app/notes/plan.md in the Viewer."), finished(),
      prompt("and the report", at: "10:05:00"), call("s1", "SendUserFile", ["files": ["out/chart.png", "/tmp/report.pdf"]]), returned("s1", "Sent."), finished()
    ]
    let turns = try transcript(frames).turns.map(\.id)
    let items = try kept(frames)

    #expect(items.map(\.id) == ["page:localhost:5173", "file:/work/app/notes/plan.md", "file:/work/app/out/chart.png", "file:/tmp/report.pdf"])
    #expect(items.map(\.kind) == [.page, .file, .file, .file])
    #expect(items.map(\.turn) == [turns[0], turns[0], turns[1], turns[1]])
    #expect(items.map(\.origin) == [.preview, .showFile, .sendFile, .sendFile])
    #expect(items.map(\.label) == ["localhost:5173", "plan.md", "chart.png", "report.pdf"])
    #expect(items.map(\.place) == ["localhost:5173", "notes", "out", "tmp"])
  }

  @Test func aPageTakesItsPictureFromThePreviewResult() throws {
    let items = try kept([prompt("go"), call("p1", preview, ["url": "example.com"]), loaded("p1", "https://example.com/")])

    #expect(items[0].picture?.data == Data("picture".utf8))
    #expect(items[0].address == "https://example.com/")
  }

  @Test func aSiteShownAgainKeepsItsPlaceAndFirstTurnAndTakesTheLaterPage() throws {
    let frames = [
      prompt("one"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/"), call("f1", showFile, ["path": "a.md"]), returned("f1", "Shown."), finished(),
      prompt("two", at: "10:05:00"), call("p2", preview, ["url": "http://LOCALHOST:5173/settings"]), loaded("p2", "http://LOCALHOST:5173/settings", picture: "bGF0ZXI="), finished()
    ]
    let first = try transcript(frames).turns[0].id
    let items = try kept(frames)

    #expect(items.map(\.id) == ["page:localhost:5173", "file:/work/app/a.md"])
    #expect(items[0].address == "http://LOCALHOST:5173/settings")
    #expect(items[0].turn == first)
    #expect(items[0].picture?.data == Data("later".utf8))
  }

  @Test func pagesMatchByHostAndPort() throws {
    let items = try kept([
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/"), call("p2", preview, [:]), loaded("p2", "http://localhost:3000/"),
      call("p3", preview, [:]), loaded("p3", "https://example.com/docs"), call("p4", preview, [:]), loaded("p4", "http://example.com:8080/"),
      call("p5", preview, [:]), loaded("p5", "file:///work/app/site/index.html")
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

  @Test func openedPagesComeFirstInTheOrderTheyWereOpened() throws {
    let frames = [
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/"), call("f1", showFile, ["path": "missing.md"]), returned("f1", "No file.", isError: true),
      call("f2", showFile, ["path": "a.md"]), returned("f2", "Shown.")
    ]
    let opened = [OpenedPage(address: "https://later.example/", title: "Later"), OpenedPage(address: "https://docs.example/a", title: "Docs")]
    let items = try kept(frames, opened: opened)

    #expect(items.map(\.id) == ["page:later.example", "page:docs.example", "page:localhost:5173", "file:/work/app/a.md"])
    #expect(items.map(\.isPinned) == [false, false, true, true])
    #expect(items[0].turn == nil)
    #expect(items[1].label == "Docs")
  }

  @Test func aPageTheConversationAlsoShowedIsTheConversations() throws {
    let frames = [prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/")]
    let turn = try transcript(frames).turns[0].id
    let items = try kept(frames, opened: [OpenedPage(address: "http://localhost:5173/admin", title: "Admin")])

    #expect(items.map(\.id) == ["page:localhost:5173"])
    #expect(items[0].origin == .preview)
    #expect(items[0].turn == turn)
    #expect(items[0].address == "http://localhost:5173/")
  }

  @Test func aBlankPageHasNoSite() {
    #expect(ViewerItems.pageId(URL(string: "about:blank")!) == nil)
    #expect(ViewerItems.pageId(URL(string: "https://Example.com:8443/a?b#c")!) == "page:example.com:8443")
    #expect(ViewerItems.fileId(URL(filePath: "/work/app/docs/../a.md")) == "file:/work/app/a.md")
  }

  // MARK: The list

  private func page(_ site: String, title: String = "", origin: ViewerItem.Origin = .preview) -> ViewerItem {
    ViewerItem(id: "page:\(site)", kind: .page, origin: origin, address: "http://\(site)/", title: title)
  }

  private func file(_ path: String, origin: ViewerItem.Origin = .showFile) -> ViewerItem {
    ViewerItem(id: "file:\(path)", kind: .file, origin: origin, address: path)
  }

  @Test func webPagesComeBeforeFilesEachPinnedFirst() {
    let filePage = ViewerItem(id: "page:/work/doc.html", kind: .page, origin: .opened, address: "file:///work/doc.html")
    let current = [file("/browsed.md", origin: .browsed), page("u.test", origin: .opened), page("b.test", origin: .browser), file("/a.md"), page("a.test")]
    let kept = [page("u.test", origin: .opened), page("a.test", title: "A"), page("c.test"), file("/a.md"), filePage]
    let listed = ViewerItems.listed(current, kept: kept, passing: [file("/browsed.md", origin: .browsed), page("b.test", origin: .browser), page("d.test", origin: .browser)])

    #expect(listed.map(\.id) == ["page:a.test", "page:c.test", "page:u.test", "page:b.test", "page:d.test", "file:/a.md", "file:/browsed.md", "page:/work/doc.html"])
    #expect(listed.map(\.group) == [.remote, .remote, .remote, .remote, .remote, .local, .local, .local])
    #expect(listed[0].title == "A")
  }

  @Test func whatIsNoLongerKeptOrPassingLeavesTheList() {
    let current = [page("a.test"), page("gone.test", origin: .browser), file("/old.md", origin: .browsed), file("/a.md")]
    let listed = ViewerItems.listed(current, kept: [page("a.test"), file("/a.md")], passing: [file("/new.md", origin: .browsed)])

    #expect(listed.map(\.id) == ["page:a.test", "file:/a.md", "file:/new.md"])
  }

  @Test func aKeptItemWinsOverAPassingOne() {
    let current = [page("a.test"), page("live.test", origin: .browser), file("/a.md")]
    let listed = ViewerItems.listed(current, kept: [page("a.test"), file("/a.md"), page("live.test", title: "Kept")], passing: [page("live.test", origin: .browser)])

    #expect(listed.map(\.id) == ["page:a.test", "page:live.test", "file:/a.md"])
    #expect(listed[1].isPinned)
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
