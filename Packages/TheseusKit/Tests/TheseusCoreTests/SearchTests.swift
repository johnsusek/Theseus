import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
@testable import TheseusCore

struct SearchFileMetadataTests {
  @Test func watcherReportsTheChangedTranscriptPath() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "search-watch-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let project = root.appending(path: "project")
    let session = project.appending(path: "session.jsonl")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try Data([1]).write(to: session)

    let reported = try await withThrowingTaskGroup(of: Bool.self) { tasks in
      tasks.addTask {
        for await event in treeFileChanges(in: root) {
          switch event {
          case .watching: try Data([1, 2]).write(to: session)
          case .paths(let files, _) where files.contains("project/session.jsonl"): return true
          case .unavailable: return false
          default: continue
          }
        }

        return false
      }
      tasks.addTask {
        try await Task.sleep(for: .seconds(5))
        return false
      }
      defer { tasks.cancelAll() }
      return try await tasks.next() ?? false
    }

    #expect(reported)
  }

  @Test func fileEventsInvalidateOnlyTheirFilesOrSubtrees() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "search-stats-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }

    let project = root.appending(path: "project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    let session = project.appending(path: "session.jsonl")
    let other = root.appending(path: "other.jsonl")
    try Data([1]).write(to: session)
    try Data([2]).write(to: other)
    var cache = SearchFileMetadata(directory: root)
    cache.update(.watching)
    let original = cache.stat(session)
    let otherOriginal = cache.stat(other)
    #expect(original != .missing && original != .unreadable)
    #expect(otherOriginal != .missing && otherOriginal != .unreadable)

    try Data([1, 2]).write(to: session)
    try Data([3, 4]).write(to: other)
    cache.update(.paths(files: ["project/session.jsonl"], subtrees: []))
    #expect(cache.stat(session) != original)
    #expect(cache.stat(other) == otherOriginal)

    try FileManager.default.removeItem(at: project)
    cache.update(.paths(files: [], subtrees: ["project"]))
    #expect(cache.stat(session) == .missing)
    #expect(cache.stat(other) == otherOriginal)

    cache.update(.rescan)
    #expect(cache.stat(other) != otherOriginal)
    cache.update(.unavailable)
    try FileManager.default.removeItem(at: other)
    #expect(cache.stat(other) == .missing)
  }
}

struct SearchCursorJournalTests {
  @Test func replaysCompleteBatchesForTheCurrentCheckpoint() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "search-journal-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "batches.jsonl")
    let journal = SearchCursorJournal<Int>(file: file)
    let obsolete = UUID()
    let current = UUID()
    _ = try journal.append(["stale": 1], after: obsolete)
    _ = try journal.append(["first": 2, "second": 3], after: current)

    let torn = try FileHandle(forWritingTo: file)
    _ = try torn.seekToEnd()
    try torn.write(contentsOf: Data(#"{"checkpoint":"partial"#.utf8))
    try torn.close()

    let size = try journal.append(["second": 4], after: current)
    #expect(size == UInt64(try Data(contentsOf: file).count))
    #expect(journal.entries(after: current) == ["first": 2, "second": 4])
    #expect(journal.entries(after: UUID()).isEmpty)

    journal.clear()
    #expect(journal.entries(after: current).isEmpty)
  }
}

struct SearchHistoryCacheTests {
  @Test func givesTheMostRecentOversizedConversationOneSlot() {
    let now = Date.now
    let large = URL(filePath: "/large.jsonl")
    let olderLarge = URL(filePath: "/older.jsonl")
    let small = URL(filePath: "/small.jsonl")
    let budget = SearchHistoryCache.byteLimit
    let candidates = [
      SearchHistoryCache.Candidate(file: olderLarge, updatedAt: now - 2, bytes: budget + 1),
      SearchHistoryCache.Candidate(file: large, updatedAt: now - 1, bytes: budget + 1),
      SearchHistoryCache.Candidate(file: small, updatedAt: now, bytes: 1)
    ]
    var cache = SearchHistoryCache()
    cache.retain(candidates, listed: Set(candidates.map(\.file.path)))

    #expect(Set(cache.retained.keys) == [large, small])
  }

  @Test func keepsTheSnapshotAcrossIdlePassesAndReadsNewFrames() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "search-history-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "session.jsonl")
    let first = try prompt("First").encoded() + Data([10])
    try first.write(to: file)
    let candidate = SearchHistoryCache.Candidate(file: file, updatedAt: .now, bytes: SearchHistoryCache.byteLimit + 1)
    var cache = SearchHistoryCache()
    cache.retain([candidate], listed: [file.path])
    #expect(try SearchText.turns(of: cache.read(file)).map(\.prompt) == ["First"])
    #expect(try SearchText.turns(of: cache.read(file)).map(\.prompt) == ["First"])

    cache.retain([], listed: [])
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: said("New reply").encoded() + Data([10]))
    try handle.close()
    cache.retain([candidate], listed: [file.path])
    let incremental = try SearchText.turns(of: cache.read(file))
    #expect(incremental == SearchText.turns(of: try Transcript(contentsOf: file)))
    #expect(incremental.first?.text.contains("New reply") == true)
  }
}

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
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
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

  @Test func nestedMarkersStayInsideALongerFence() {
    let markdown = ["   ````markdown", "```", "~~~~", "```` with text", "    ````", "**untouched**", "   ````` ", "## *After*"].joined(separator: "\r\n")
    let code = "```\n~~~~\n```` with text\n    ````\n**untouched**"

    #expect(SearchText.plain(markdown) == code + "\nAfter")
    #expect(fencedBlocks(markdown).map(\.code) == [code])

    if let block = fencedBlocks(markdown).first {
      #expect(markdown[block.end...] == "\r\n## *After*")
    }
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
    let named = "theseusId == \"conversation/*\" || theseusId == \"artifact/*\" || theseusId == \"trigger/*\""
    #expect(SearchResults.query("show turn") == "(textContent == \"show*\"cdw || title == \"show*\"cdw) && (textContent == \"turn*\"cdw || title == \"turn*\"cdw) && (textContent == \"show*\"cdw || textContent == \"turn*\"cdw || \(named))")
    #expect(SearchResults.query("a\"b*") == "(textContent == \"a\\\"b\\**\"cdw || title == \"a\\\"b\\**\"cdw) && (textContent == \"a\\\"b\\**\"cdw || \(named))")
  }

  @Test func targetsRoundTrip() {
    for target in [SearchTarget.turn(session: "agent-a1", turn: 3, part: 1), .conversation(session: "s1"), .libraryItem(folder: "/work/app/site"), .trigger(file: "/work/app/.claude/triggers/nightly.md")] {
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
      SearchHit(target: .trigger(file: "/a/.claude/triggers/t.md"), project: "/a", title: "Nightly", date: nil),
      SearchHit(target: .conversation(session: "s1"), project: "/a", title: "Old", date: day(5)),
      SearchHit(target: .conversation(session: "s4"), project: "/a", title: "Titled only", date: day(1))
    ]
    let groups = SearchResults.groups(hits, project: "/a")

    #expect(groups.map(\.title) == ["Nightly", "Titled only", "New", "Old", "Elsewhere"])
    #expect(groups[1].target == .conversation(session: "s4"))
    #expect(groups[3].target == .turn(session: "s1", turn: 5, part: 1))
    #expect(groups[3].turns.map(\.target) == [.turn(session: "s1", turn: 5, part: 1), .turn(session: "s1", turn: 2, part: 0)])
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
}

struct SearchChangesTests {
  let day = Date(timeIntervalSinceReferenceDate: 86400)

  func turn(_ number: Int, _ text: String) -> TurnText { TurnText(turn: number, date: day, prompt: "Prompt \(number)", text: text) }

  func changes(_ turns: [TurnText], title: String = "Fix the build", after previous: SearchChanges? = nil) -> SearchChanges {
    SearchChanges(previous: previous?.indexed ?? [:], conversations: [SearchConversation(session: "s1", title: title, turns: turns)])
  }

  @Test func firstReadSubmitsEveryTurnAndTheConversation() {
    let first = changes([turn(0, "one"), turn(1, "two")])

    #expect(first.submit.map(\.target) == [.conversation(session: "s1"), .turn(session: "s1", turn: 0, part: 0), .turn(session: "s1", turn: 1, part: 0)])
    #expect(first.submit[0].text == nil)
    #expect(first.submit[0].prompt == "Prompt 0")
    #expect(first.removing.isEmpty)
  }

  @Test func unchangedTranscriptSubmitsNothing() {
    let first = changes([turn(0, "one"), turn(1, "two")])
    let again = changes([turn(0, "one"), turn(1, "two")], after: first)

    #expect(again.submit.isEmpty)
    #expect(again.removing.isEmpty)
    #expect(again.indexed == first.indexed)
  }

  @Test func appendedTurnSubmitsOnlyItAndTheConversation() {
    let first = changes([turn(0, "one")])
    let later = TurnText(turn: 1, date: day.addingTimeInterval(60), prompt: "Prompt 1", text: "two")
    let appended = changes([turn(0, "one"), later], after: first)

    #expect(appended.submit.map(\.target) == [.conversation(session: "s1"), .turn(session: "s1", turn: 1, part: 0)])
  }

  @Test func changedTurnWithFewerPartsRemovesTheRest() {
    let long = String(repeating: "word ", count: 2000)
    let first = changes([turn(0, long)])
    let shorter = changes([turn(0, "short now")], after: first)

    let parts = SearchText.parts(long).count

    #expect(parts > 1)
    #expect(first.indexed["s1"]?.turns[0]?.parts == parts)
    #expect(shorter.submit.map(\.target) == [.turn(session: "s1", turn: 0, part: 0)])
    #expect(shorter.removing == (1..<parts).map { "turn/s1/0/\($0)" })
  }

  @Test func removedTurnAndConversationRemoveTheirItems() {
    let first = SearchChanges(previous: [:], conversations: [SearchConversation(session: "s1", title: "Main", turns: [turn(0, "one"), turn(1, "two")]), SearchConversation(session: "agent-a1", title: "Agent", turns: [turn(0, "three")])])
    let trimmed = SearchChanges(previous: first.indexed, conversations: [SearchConversation(session: "s1", title: "Main", turns: [turn(0, "one")])])

    #expect(trimmed.submit.isEmpty)
    #expect(Set(trimmed.removing) == ["turn/s1/1/0", "conversation/agent-a1", "turn/agent-a1/0/0"])
    #expect(trimmed.indexed["agent-a1"] == nil)
  }

  @Test func retitleChangesMetadataWithoutSubmittingTurnText() {
    let first = changes([turn(0, "one"), turn(1, "two")])
    let retitled = changes([turn(0, "one"), turn(1, "two")], title: "Fix the tests", after: first)
    let project = URL(filePath: "/tmp/app")
    var source = SearchSource(id: "s1", file: project.appending(path: "s1.jsonl"), project: project, projectName: "app", title: "Fix the build", updatedAt: day, agents: [])
    let previous = SearchMetadata(source)
    source.title = "Fix the tests"
    let renamed = SearchMetadata(source)
    let updates = renamed.updates(from: previous, indexed: retitled.indexed, excluding: ["turn/s1/1/0"])

    #expect(retitled.submit.isEmpty)
    #expect(retitled.removing.isEmpty)
    #expect(Set(updates.map(\.identifier)) == ["conversation/s1", "turn/s1/0/0"])
    #expect(updates.allSatisfy { $0.title == "Fix the tests" })
  }
}
