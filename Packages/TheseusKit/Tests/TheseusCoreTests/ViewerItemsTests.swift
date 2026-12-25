import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
import TheseusCore

@Suite struct ViewerItemsTests {
  private let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let preview = "mcp__Claude_Browser__preview_start"
  private let showFile = "mcp__theseus__show_file"

  /// A `preview_start` result as a live frame carries it: the picture of the page, and the address it loaded in the result's `_meta`.
  private func loaded(_ id: String, _ address: String, picture: String = "cGljdHVyZQ==") -> JSONValue {
    let content: JSONValue = [["type": "text", "text": "The user sees it in the Viewer."], ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(picture)]]]

    return ["type": "user", "uuid": .string("r-" + id), "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": content, "is_error": false]]], "parent_tool_use_id": nil, "tool_use_result": ["content": content, "_meta": [pageAddressKey: .string(address)]]]
  }

  private func kept(_ frames: [JSONValue], opened: [ViewerEntry] = []) throws -> [ViewerItem] {
    ViewerItems.kept(opened: opened, shown: [ViewerItems.shown(in: ViewerTranscript(session: "s1", transcript: try transcript(frames), folder: folder))])
  }

  private func file(_ path: String) -> ViewerEntry { ViewerEntry(id: "file:" + path, address: path) }

  @Test func pagesAndFilesComeInTheOrderTheyFirstAppeared() throws {
    let frames = [
      prompt("show me"), call("p1", preview, ["name": "dev"]), loaded("p1", "http://localhost:5173/"),
      call("f1", showFile, ["path": "notes/plan.md"]), returned("f1", "Shown /work/app/notes/plan.md in the Viewer."), finished(),
      prompt("and the report", at: "10:05:00"), call("s1", "SendUserFile", ["files": ["out/chart.png", "/tmp/report.pdf"]]), returned("s1", "Sent."), finished()
    ]
    let turns = try transcript(frames).turns.map(\.id)
    let items = try kept(frames)

    #expect(items.map(\.id) == ["page:localhost:5173", "file:/work/app/notes/plan.md", "file:/work/app/out/chart.png", "file:/tmp/report.pdf"])
    #expect(items.map(\.kind) == [.web, .file, .file, .file])
    #expect(items.map(\.turn) == [turns[0], turns[0], turns[1], turns[1]])
    #expect(items.map(\.origin) == [.preview, .showFile, .sendFile, .sendFile])
    #expect(items.map(\.label) == ["localhost:5173", "plan.md", "chart.png", "report.pdf"])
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

  @Test func anAddressGivesBackItsItemsId() {
    #expect(ViewerItems.id(ofAddress: "/work/app/notes.md") == "file:/work/app/notes.md")
    #expect(ViewerItems.id(ofAddress: "http://LocalHost:5173/docs") == "page:localhost:5173")
    #expect(ViewerItems.id(ofAddress: "file:///work/app/index.html") == "page:/work/app/index.html")
    #expect(ViewerItems.id(ofAddress: "mod://plugin/pane") == "page:mod://plugin/pane")
    #expect(ViewerItems.id(ofAddress: "about:blank") == nil)
    #expect(ViewerItems.id(ofAddress: "") == nil)
  }

  @Test func aTabLinkKeepsItsAddressAndTitle() {
    let entry = ViewerEntry(id: "page:localhost:5173", address: "http://localhost:5173/docs", title: "Docs")
    let link = ItemLink.tab(entry, project: folder)

    #expect(link?.kind == .tab)
    #expect(link.flatMap(ViewerEntry.init(tab:)) == entry)
    #expect(ItemLink.tab(ViewerEntry(id: "page:other", address: entry.address), project: folder) == nil)
    #expect(ViewerEntry(tab: ItemLink(.page, project: folder, key: entry.address, title: "")) == nil)
  }

  @Test func aPinnedFileKeepsItsIdOnceTheFileGoes() throws {
    // Under /private, which the file system drops from a path only while the file is there.
    let file = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
    try Data("notes".utf8).write(to: file)
    let entry = ViewerEntry(id: ViewerItems.fileId(file), address: file.path)
    let link = try #require(ItemLink.tab(entry, project: folder))
    let before = ViewerItems.id(ofAddress: file.path)

    try FileManager.default.removeItem(at: file)
    #expect(ViewerEntry(tab: link)?.id == entry.id)
    #expect(ViewerItems.id(ofAddress: file.path) == before)
  }

  @Test func aPinnedFilePageKeepsItsAnchorUnderThePathOfItsId() {
    let entry = ViewerEntry(id: "page:/work/app/index.html", address: "file:///work/app/docs/../index.html#top")

    #expect(ItemLink.tab(entry, project: folder)?.key == "file:///work/app/index.html#top")
  }

  @Test func pagesMatchByHostAndPort() throws {
    let items = try kept([
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/"), call("p2", preview, [:]), loaded("p2", "http://localhost:3000/"),
      call("p3", preview, [:]), loaded("p3", "https://example.com/docs"), call("p4", preview, [:]), loaded("p4", "http://example.com:8080/"),
      call("p5", preview, [:]), loaded("p5", "file:///work/app/site/index.html")
    ])

    #expect(items.map(\.id) == ["page:localhost:5173", "page:localhost:3000", "page:example.com", "page:example.com:8080", "page:/work/app/site/index.html"])
    #expect(items.map(\.label) == ["localhost:5173", "localhost:3000", "example.com", "example.com:8080", "index.html"])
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

  @Test func openedPagesAndFilesComeFirstInTheOrderTheyWereOpened() throws {
    let frames = [
      prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/"), call("f1", showFile, ["path": "missing.md"]), returned("f1", "No file.", isError: true),
      call("f2", showFile, ["path": "a.md"]), returned("f2", "Shown.")
    ]
    let opened = [ViewerEntry(id: "page:later.example", address: "https://later.example/", title: "Later"), ViewerEntry(id: "file:/work/b.md", address: "/work/b.md"), ViewerEntry(id: "page:docs.example", address: "https://docs.example/a", title: "Docs")]
    let items = try kept(frames, opened: opened)

    #expect(items.map(\.id) == ["page:later.example", "file:/work/b.md", "page:docs.example", "page:localhost:5173", "file:/work/app/a.md"])
    #expect(items.map(\.kind) == [.web, .file, .web, .web, .file])
    #expect(items.map(\.isFromClaude) == [false, false, false, true, true])
    #expect(items[0].turn == nil)
    #expect(items[2].label == "Docs")
  }

  @Test func aPageTheConversationAlsoShowedIsTheConversations() throws {
    let frames = [prompt("go"), call("p1", preview, [:]), loaded("p1", "http://localhost:5173/")]
    let turn = try transcript(frames).turns[0].id
    let items = try kept(frames, opened: [ViewerEntry(id: "page:localhost:5173", address: "http://localhost:5173/admin", title: "Admin")])

    #expect(items.map(\.id) == ["page:localhost:5173"])
    #expect(items[0].origin == .preview)
    #expect(items[0].turn == turn)
    #expect(items[0].address == "http://localhost:5173/")
  }

  @Test func filesAndFoldersARepliesLinksToAreKeptWhenTheyExist() throws {
    let frames = [
      prompt("go"), call("f1", showFile, ["path": "shown.md"]), returned("f1", "Shown."),
      said("See [Plan](notes/plan.md:12), [the site](https://example.com), [Shown](shown.md), `~/Code/Lab/` and `/gone/file.txt` and `not/absolute.md`."), finished()
    ]
    let turn = try transcript(frames).turns[0].id
    let shown = ViewerItems.shown(in: ViewerTranscript(session: "s1", transcript: try transcript(frames), folder: folder)) { $0.path != "/gone/file.txt" }
    let items = ViewerItems.kept(opened: [file("/work/app/notes/plan.md")], shown: [shown])
    let home = FileManager.default.homeDirectoryForCurrentUser.path

    #expect(items.map(\.id) == ["file:/work/app/notes/plan.md", "file:/work/app/shown.md", "file:\(home)/Code/Lab"])
    #expect(items.map(\.origin) == [.linked, .showFile, .linked])
    #expect(items[0].turn == turn)
  }

  @Test func anItemTwoConversationsShowedKeepsTheFirstConversationsTurn() throws {
    let first = try transcript([prompt("go"), call("f1", showFile, ["path": "a.md"]), returned("f1", "Shown.")])
    let second = try transcript([prompt("again"), call("f2", showFile, ["path": "a.md"]), returned("f2", "Shown."), call("f3", showFile, ["path": "b.md"]), returned("f3", "Shown.")])
    let shown = [ViewerItems.shown(in: ViewerTranscript(session: "one", transcript: first, folder: folder)), ViewerItems.shown(in: ViewerTranscript(session: "two", transcript: second, folder: folder))]
    let items = ViewerItems.kept(opened: [file("/work/app/a.md")], shown: shown)

    #expect(items.map(\.id) == ["file:/work/app/a.md", "file:/work/app/b.md"])
    #expect(items.map(\.session) == ["one", "two"])
    #expect(items[0].turn == first.turns[0].id)
    #expect(items[0].origin == .showFile)
  }

  @Test func aRenamedFileTakesWhatTheUserOpenedToItsNewPathInPlace() throws {
    let frames = [prompt("go"), call("f1", showFile, ["path": "shown.md"]), returned("f1", "Shown.")]
    var opened = [file("/work/app/a.md"), ViewerEntry(id: "page:docs.example", address: "https://docs.example/a", title: "Docs")]
    var items = try kept(frames, opened: opened)

    ViewerItems.rename("file:/work/app/a.md", to: file("/work/app/b.md"), opened: &opened, kept: &items)
    #expect(opened.map(\.id) == ["file:/work/app/b.md", "page:docs.example"])
    #expect(items.map(\.label) == ["b.md", "Docs", "shown.md"])
    #expect(try kept(frames, opened: opened) == items)

    ViewerItems.rename("file:/work/app/b.md", to: file("/work/app/a.md"), opened: &opened, kept: &items)
    #expect(items.map(\.id) == ["file:/work/app/a.md", "page:docs.example", "file:/work/app/shown.md"])
    #expect(try kept(frames, opened: opened) == items)
  }

  @Test func aRenameLeavesWhatTheConversationShowedAndWhatTheNewPathKeeps() throws {
    let frames = [prompt("go"), call("f1", showFile, ["path": "a.md"]), returned("f1", "Shown.")]
    var opened = [file("/work/app/a.md"), file("/work/app/c.md")]
    var items = try kept(frames, opened: opened)

    ViewerItems.rename("file:/work/app/a.md", to: file("/work/app/b.md"), opened: &opened, kept: &items)
    #expect(opened == [file("/work/app/c.md")])
    #expect(items.map(\.id) == ["file:/work/app/a.md", "file:/work/app/c.md"])
    #expect(items[0].origin == .showFile)

    ViewerItems.rename("file:/work/app/c.md", to: file("/work/app/a.md"), opened: &opened, kept: &items)
    #expect(opened.isEmpty)
    #expect(items.map(\.id) == ["file:/work/app/a.md"])
  }

  @Test func aBlankPageHasNoSite() {
    #expect(ViewerItems.pageId(URL(string: "about:blank")!) == nil)
    #expect(ViewerItems.pageId(URL(string: "https://Example.com:8443/a?b#c")!) == "page:example.com:8443")
    #expect(ViewerItems.fileId(URL(filePath: "/work/app/docs/../a.md")) == "file:/work/app/a.md")
  }

  @Test func anItemsKindComesFromItsAddressOrItsFileId() {
    let addresses = ["https://example.com/", "", "file:///work/app/index.html", "artifact://abc/index.html", "mount://abc/", "mod://plugin/pane"]

    #expect(addresses.map(ViewerItem.Kind.init(pageAddress:)) == [.web, .web, .web, .webArtifact, .applet, .mod])
    #expect(addresses.map(ViewerItem.Kind.init(pageAddress:)).map(\.isInternal) == [false, false, false, true, true, true])
    #expect(ViewerItem(id: "file:/work/app/a.md", origin: .opened, address: "/work/app/a.md").kind == .file)
  }

  @Test func aPageThatMovesToAnotherSchemeTakesItsKind() {
    var item = ViewerItem(id: "page:example.com", origin: .opened, address: "https://example.com/")

    item.address = "artifact://abc/index.html"

    #expect(item.kind == .webArtifact)
    #expect(item.kind.isInternal)
    #expect(!item.kind.canOpenInBrowser)
  }

  @Test func anAppletTabOrModPaneIsItsWholeAddress() {
    #expect(ViewerItems.pageId(URL(string: "mount://abc/notes")!) == "page:mount://abc/notes")
    #expect(ViewerItems.pageId(URL(string: "mod://plugin/pane")!) == "page:mod://plugin/pane")
    #expect(ViewerItems.pageId(URL(string: "artifact://abc/index.html")!) == "page:abc")
  }
}
