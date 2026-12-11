import Foundation
import Testing
import ClaudeEngine
import ClaudeWorkspace

struct SearchTextTests {
  @Test func collapsedRowsKeepTheirSummaryButNotTheirDetail() throws {
    let shown = try transcript([
      prompt("Tidy the build"), call("b1", "Bash", ["command": "make clean", "description": "Clean the build"]), returned("b1", "removed hidden-output-line"),
      call("b2", "Read", ["file_path": "/work/Makefile"]), returned("b2", "all: app"), said("Cleaned **it** up, see [the docs](https://example.com)."), finished()
    ])
    let turns = SearchText.turns(of: shown)

    #expect(turns.count == 1)
    #expect(turns[0].prompt == "Tidy the build")
    #expect(turns[0].text.contains("Tidy the build"))
    #expect(turns[0].text.contains("Cleaned it up, see the docs."))
    #expect(!turns[0].text.contains("hidden-output-line"))
    #expect(!turns[0].text.contains("all: app"))
    #expect(!turns[0].text.contains("https://example.com"))
  }

  @Test func longPromptsCountWhole() throws {
    let long = String(repeating: "word ", count: 400) + "needle"
    let turns = SearchText.turns(of: try transcript([prompt(long), said("Ok."), finished()]))

    #expect(turns[0].text.contains("needle"))
  }

  @Test func subagentTurnsComeFromTheirOwnTranscript() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "search-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "s1.jsonl")

    try lines([
      ["type": "user", "uuid": "u1", "timestamp": "2026-12-03T10:00:00.000Z", "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Look around"]],
      assistant("m1", ["type": "tool_use", "id": "agent-1", "name": "Agent", "input": ["description": "Scan", "prompt": "Scan it", "subagent_type": "Explore"]]),
      ["type": "user", "uuid": "u2", "toolUseResult": ["status": "completed", "agentId": "a1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "agent-1", "content": "Found two files"]]]]
    ], to: session)
    try lines([
      ["type": "user", "uuid": "x1", "isSidechain": true, "message": ["role": "user", "content": "Scan it"]],
      assistant("x4", ["type": "text", "text": "Two zebrafiles."])
    ], to: root.appending(path: "s1/subagents/agent-a1.jsonl"))
    try #"{"toolUseId":"agent-1","spawnDepth":1,"finished":true}"#.write(to: root.appending(path: "s1/subagents/agent-a1.meta.json"), atomically: true, encoding: .utf8)

    let main = try Transcript(contentsOf: session)
    let agent = try #require(main.agentTranscript("agent-1"))

    #expect(!SearchText.turns(of: main).contains { $0.text.contains("zebrafiles") })
    #expect(SearchText.turns(of: agent).map(\.text) == ["Scan it\nTwo zebrafiles."])
  }

  @Test func plainDropsMarkdown() {
    #expect(SearchText.plain("## Fees\n\n```swift\nlet x = 1\n```\n- `code` and _soft_ [link](https://a.b)\n[\u{25B8} More](theseus-toggle:1/0/details0)") == "Fees\n\nlet x = 1\n- code and soft link\nMore")
    #expect(SearchText.plain("Run *this*:\n```python\ndef __init__(self, **kwargs): return 2*3*4\n# glob src/**/*.py\n```\nand _that_") == "Run this:\ndef __init__(self, **kwargs): return 2*3*4\n# glob src/**/*.py\nand that")
  }

  @Test func partsStayUnderTheLimitAndOverlapByALine() {
    let text = (1...30).map { "line \($0) " + String(repeating: "x", count: 20) }.joined(separator: "\n")
    let parts = SearchText.parts(text, limit: 200)

    #expect(parts.count > 1)
    #expect(parts.allSatisfy { $0.count <= 230 })
    #expect(parts[1].hasPrefix(parts[0].components(separatedBy: "\n").last ?? "-"))
    #expect(SearchText.parts("short", limit: 200) == ["short"])
  }

  private func assistant(_ uuid: String, _ block: JSONValue) -> JSONValue {
    ["type": "assistant", "uuid": .string(uuid), "message": ["id": .string(uuid), "model": "x", "role": "assistant", "content": [block]]]
  }

  private func lines(_ frames: [JSONValue], to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try frames.map { String(decoding: try $0.encoded(), as: UTF8.self) }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
  }
}

struct SearchResultsTests {
  @Test func queryNeedsEveryWordAtAWordStart() {
    #expect(SearchResults.query("  ") == nil)
    #expect(SearchResults.query("show turn") == "(textContent == \"show*\"cdw || title == \"show*\"cdw) && (textContent == \"turn*\"cdw || title == \"turn*\"cdw)")
    #expect(SearchResults.query("a\"b*") == "(textContent == \"a\\\"b\\**\"cdw || title == \"a\\\"b\\**\"cdw)")
  }

  @Test func targetsRoundTrip() {
    for target in [SearchTarget.turn(session: "agent-a1", turn: 3, part: 1), .artifact(folder: "/work/app/site"), .trigger(file: "/work/app/.claude/triggers/nightly.md")] {
      #expect(SearchTarget(identifier: target.identifier) == target)
    }

    #expect(SearchTarget(identifier: "turn/s1/x/0") == nil)
  }

  @Test func groupsKeepEveryTurnPerSessionAndPutTheWindowsProjectFirst() {
    let day = { (number: Double) in Date(timeIntervalSinceReferenceDate: number * 86400) }
    let hits = [
      SearchHit(target: .turn(session: "s3", turn: 1, part: 0), project: "/b", title: "Elsewhere", date: day(10)),
      SearchHit(target: .turn(session: "s1", turn: 2, part: 0), project: "/a", title: "Old", date: day(2)),
      SearchHit(target: .turn(session: "s1", turn: 5, part: 2), project: "/a", title: "Old", date: day(5)),
      SearchHit(target: .turn(session: "s1", turn: 5, part: 1), project: "/a", title: "Old", date: day(5)),
      SearchHit(target: .turn(session: "s2", turn: 1, part: 0), project: "/a", title: "New", date: day(9)),
      SearchHit(target: .trigger(file: "/a/.claude/triggers/t.md"), project: "/a", title: "Nightly", date: nil)
    ]
    let groups = SearchResults.groups(hits, project: "/a")

    #expect(groups.map(\.title) == ["Nightly", "New", "Old", "Elsewhere"])
    #expect(groups[2].target == .turn(session: "s1", turn: 5, part: 1))
    #expect(groups[2].turns.map(\.target) == [.turn(session: "s1", turn: 5, part: 1), .turn(session: "s1", turn: 2, part: 0)])
    #expect(groups[0].turns.isEmpty)
  }

  @Test func snippetStartsNearTheFirstWordStartMatch() {
    let text = String(repeating: "filler ", count: 30) + "then call showTurn here\nand more"
    let snippet = SearchResults.snippet(text, title: "Turn order", words: ["turn"], length: 60)
    let matched = snippet.matches.map { String(snippet.text[$0]) }

    #expect(snippet.text.hasPrefix("\u{2026}"))
    #expect(snippet.text.contains("showTurn here and more"))
    #expect(matched == ["Turn"])
  }

  @Test func snippetShowsOnlyTextThatMatches() {
    let titleOnly = SearchResults.snippet("Done. sleep 8 finished.", title: "Hunt for the egg", words: ["hunt"])

    #expect(titleOnly.text == "Hunt for the egg")
    #expect(titleOnly.matches.map { String(titleOnly.text[$0]) } == ["Hunt"])
    #expect(SearchResults.snippet("Create hunt.txt in the project", title: "Hunt", words: ["hunt"]).text == "Create hunt.txt in the project")
    #expect(SearchResults.snippet("Create hunt.txt in the project", title: "Recipes", words: ["zz"]).text == "")
    #expect(SearchResults.snippet("rehunting", title: "Recipes", words: ["hunt"]).text == "")
  }

  @Test func filesMatchEveryWordInTheirName() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { try? FileManager.default.removeItem(at: base) }

    for path in ["App/SearchIndexer.swift", "App/Search.md", "build/SearchIndexer.o"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    let found = SearchResults.files("search index", root: base, skipped: [], ignored: [base.appending(path: "build").path])

    #expect(found.map(\.lastPathComponent) == ["SearchIndexer.swift"])
  }
}
