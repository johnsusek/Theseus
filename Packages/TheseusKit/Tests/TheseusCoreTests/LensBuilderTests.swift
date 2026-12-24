import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
@testable import TheseusCore

struct LensBuilderTests {
  let patch: JSONValue = [["oldStart": 1, "oldLines": 2, "newStart": 4, "newLines": 3, "lines": [" keep", "-old", "+new", "+more"]]]
  let folder = URL(filePath: "/work/app/", directoryHint: .isDirectory)
  let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]

  func builder(_ lens: TranscriptLens, exists: @escaping (URL) -> Bool = { _ in true }) -> TranscriptBuilder {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    return TranscriptBuilder(lens: lens, calendar: calendar, locale: Locale(identifier: "en_US"), fileExists: exists)
  }

  func shapes(_ transcript: Transcript, builder: inout TranscriptBuilder) -> [String] {
    builder.elements(for: TranscriptInput(transcript: transcript, folder: folder)).map(\.shape)
  }

  func shapes(_ transcript: Transcript, _ lens: TranscriptLens, exists: @escaping (URL) -> Bool = { _ in true }) -> [String] {
    var builder = builder(lens, exists: exists)
    return shapes(transcript, builder: &builder)
  }

  /// Each detail element's blocks in `transcript` through `lens`.
  func details(_ transcript: Transcript, _ lens: TranscriptLens) -> [[DetailBlock]] {
    var builder = builder(lens)
    return builder.elements(for: TranscriptInput(transcript: transcript, folder: folder)).compactMap { element in
      if case .detail(let blocks) = element.kind { blocks } else { nil }
    }
  }

  /// The file name, link and line counts heading each edit's diff in `transcript`.
  func diffHeaders(_ transcript: Transcript, exists: @escaping (URL) -> Bool = { _ in true }) -> [(file: String?, link: String?, added: Int, removed: Int)] {
    var builder = builder(.diffs, exists: exists)
    return builder.elements(for: TranscriptInput(transcript: transcript, folder: folder)).compactMap { element in
      guard case .detail(let blocks) = element.kind, case .diff(_, let file, let link, let added, let removed)? = blocks.first else { return nil }

      return (file, link?.path, added, removed)
    }
  }

  func shot(_ id: String) -> [JSONValue] {
    let result: JSONValue = ["type": "user", "uuid": .string("r-" + id), "timestamp": "2026-11-20T10:00:02.000Z", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": [image]]]], "parent_tool_use_id": nil]
    return [call(id, "mcp__burner__shot"), result]
  }

  @Test func editsAreTheirDiffsUnderTheFileName() throws {
    let transcript = try transcript([
      prompt("Fix it\nwith care"),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      call("t2", "Write", ["file_path": "/work/app/B.swift"]), returned("t2", "done", output: ["type": "create", "structuredPatch": [], "content": "one\ntwo\n"]),
      finished()
    ])
    let headers = diffHeaders(transcript)

    #expect(shapes(transcript, .diffs) == ["heading(Fix it)", "detail", "detail"])
    #expect(headers.map(\.file) == ["A.swift", "B.swift"])
    #expect(headers[0].link == "/work/app/A.swift:4" && headers[0].added == 2 && headers[0].removed == 1)
  }

  @Test func anEditToTheFileJustEditedLeavesOutItsName() throws {
    let transcript = try transcript([
      prompt("Fix"),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      call("t2", "Edit", ["file_path": "/work/app/A.swift"]), returned("t2", "done", output: ["structuredPatch": patch]),
      call("t3", "Edit", ["file_path": "/work/app/B.swift"]), returned("t3", "done", output: ["structuredPatch": patch]),
      call("t4", "Bash", ["command": "make"]), returned("t4", "ok"),
      call("t5", "Edit", ["file_path": "/work/app/B.swift"]), returned("t5", "done", output: ["structuredPatch": patch]),
      finished()
    ])

    let headers = diffHeaders(transcript)

    #expect(headers.map(\.file) == ["A.swift", nil, "B.swift", nil])
    #expect(headers.map(\.added) == [4, 2, 4, 2] && headers.map(\.removed) == [2, 1, 2, 1])
  }

  @Test func failedDeniedAndUnfinishedEditsAreLeftOut() throws {
    let transcript = try transcript([
      prompt("Try"),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "String not found", isError: true),
      call("t2", "Edit", ["file_path": "/work/app/A.swift"]), returned("t2", "Denied", isError: true, nonExecution: "user-rejected"),
      call("t3", "Edit", ["file_path": "/work/app/A.swift"]),
      finished()
    ])

    #expect(shapes(transcript, .diffs).isEmpty)
  }

  @Test func eachLensLeavesOutWhatTheOthersShow() throws {
    let transcript = try transcript([
      prompt("Look"),
      call("t1", "Read", ["file_path": "/work/app/A.swift"]), returned("t1", "a"),
      call("t2", "Grep", ["pattern": "x"]), returned("t2", "b"),
      said("Nothing to change."),
      finished(),
      prompt("Run it", at: "10:05:00"), call("t3", "Bash", ["command": "make"]), returned("t3", "ok"), finished(),
      prompt("Fix it", at: "10:10:00"), call("t4", "Edit", ["file_path": "/work/app/A.swift"]), returned("t4", "done", output: ["structuredPatch": patch]), finished()
    ])

    #expect(shapes(transcript, .diffs) == ["heading(Fix it)", "detail"])
    #expect(shapes(transcript, .commands) == ["heading(Run it)", "detail"])
    #expect(shapes(transcript, .images).isEmpty)
    #expect(shapes(transcript, .files).isEmpty)
  }

  @Test func diffsKeepOneUnchangedLineAroundEachChange() throws {
    let long: JSONValue = [["oldStart": 10, "oldLines": 8, "newStart": 10, "newLines": 9, "lines": [" a", " b", " c", "-old", "+new", " d", " e", " f", "+g"]]]
    let transcript = try transcript([prompt("Fix"), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": long]), finished()])

    guard case .diff(let lines, _, _, _, _)? = details(transcript, .diffs).first?.first else {
      Issue.record("No diff")
      return
    }

    #expect(lines == ["@@ -12,3 +12,3 @@", " c", "-old", "+new", " d", "@@ -16,1 +16,2 @@", " f", "+g"])
  }

  @Test func anEditedFileThatIsGoneHasNoLink() throws {
    let transcript = try transcript([
      prompt("Make a scratch file"),
      call("t1", "Write", ["file_path": "/work/app/Scratch.swift"]), returned("t1", "done", output: ["type": "create", "structuredPatch": [], "content": "x\n"]),
      finished()
    ])
    let headers = diffHeaders(transcript) { $0.lastPathComponent != "Scratch.swift" }

    #expect(headers.map(\.file) == ["Scratch.swift"])
    #expect(headers.first?.link == nil)
  }

  @Test func commandsAreListedAsTypedWithoutTheirOutput() throws {
    let transcript = try transcript([
      prompt("Build"),
      call("t1", "Bash", ["command": "make"]), returned("t1", "ok\nlots of output"),
      call("t2", "Bash", ["command": "make test"]), returned("t2", "1 failed", isError: true),
      call("t3", "Bash", ["command": "rm -rf build"]), returned("t3", "Denied", isError: true, nonExecution: "user-rejected"),
      finished()
    ])

    #expect(details(transcript, .commands) == [[.command("$ make")], [.command("$ make test"), .note("Failed")], [.command("$ rm -rf build"), .note("Not run")]])
  }

  @Test func aCommandIsListedFromWhenItStarts() throws {
    let running = try transcript([prompt("Build"), call("t1", "Bash", ["command": "make"])])
    var builder = builder(.commands)
    var input = TranscriptInput(transcript: running, pending: [PendingRequest(requestId: "p1")], isLive: true, activity: Activity(text: "Thinking", since: .now), folder: folder)

    #expect(builder.elements(for: input).map(\.shape) == ["heading(Build)", "detail", "activity(Thinking)", "permission(p1)"])

    input.transcript = try transcript([prompt("Build"), call("t1", "Bash", ["command": "make"]), finished()])
    input.isLive = false
    input.activity = nil
    input.pending = []

    #expect(builder.elements(for: input).compactMap { element -> [DetailBlock]? in
      if case .detail(let blocks) = element.kind { blocks } else { nil }
    } == [[.command("$ make"), .note("Stopped")]])
  }

  @Test func aBackgroundSubagentsCommandRunsWhileItDoes() throws {
    let nested: JSONValue = ["type": "assistant", "uuid": "a-n1", "timestamp": "2026-11-20T10:00:03.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "n1", "name": "Bash", "input": ["command": "make"]]]], "parent_tool_use_id": "a1"]
    let working = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished(), nested]
    let stopped: JSONValue = ["type": "system", "subtype": "task_notification", "task_id": "x1", "tool_use_id": "a1", "status": "stopped"]
    var builder = builder(.commands)
    func commands(_ frames: [JSONValue]) throws -> [[DetailBlock]] {
      builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true, folder: folder)).compactMap { element in
        if case .detail(let blocks) = element.kind { blocks } else { nil }
      }
    }

    #expect(try commands(working) == [[.command("$ make")]])
    #expect(try commands(working + [stopped]) == [[.command("$ make"), .note("Stopped")]])
  }

  @Test func aClosedNextStepCardStaysClosedInTheNextLens() throws {
    let wrapUp: JSONValue = ["recap": "Fixed.", "ask": "Commit it?", "actions": ["Commit"]]
    let transcript = try transcript([prompt("Fix"), call("t1", ToolName.wrapUp, wrapUp), returned("t1", "Shown."), finished()])
    var whole = makeBuilder()
    var diffs = builder(.diffs)

    #expect(shapes(transcript, builder: &diffs).contains { $0.hasPrefix("next(") })

    whole.toggle("0/next")
    diffs.dismissed = whole.dismissed

    #expect(shapes(transcript, builder: &diffs).isEmpty)
  }

  @Test func userCommandsAreListedAmongTheCommands() throws {
    let transcript = try transcript([prompt("<bash-input>ls</bash-input><bash-stdout>a</bash-stdout>"), finished()])

    #expect(shapes(transcript, .commands) == ["heading(ls)", "detail"])
    #expect(details(transcript, .commands) == [[.command("! ls")]])
    #expect(shapes(transcript, .diffs).isEmpty)
  }

  @Test func aLinkedFileIsListedOnceAndNotWhenTheConversationTouchedIt() throws {
    let transcript = try transcript([
      prompt("Explain"), said("See [Notes](notes.md) and [A](A.swift)."), finished(),
      prompt("Again", at: "10:05:00"), said("Still [Notes](notes.md)."), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]), finished()
    ])

    #expect(shapes(transcript, .files) == ["heading(Explain)", "tool(Linked notes.md)"])
  }

  @Test func aLaterEditTakesALinkOffAnEarlierTurn() throws {
    let first = [prompt("Explain"), said("See [A](A.swift)."), finished()]
    var builder = builder(.files)

    #expect(shapes(try transcript(first), builder: &builder) == ["heading(Explain)", "tool(Linked A.swift)"])

    let edited = first + [prompt("Fix", at: "10:05:00"), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]), finished()]
    #expect(shapes(try transcript(edited), builder: &builder).isEmpty)
  }

  @Test func fileCacheRefreshesWhenTheReplyOrProjectFolderChanges() throws {
    let first = try transcript([prompt("Explain"), said("See [A](A.swift)."), finished()])
    let revised = try transcript([prompt("Explain"), said("See [B](B.swift)."), finished()])
    let other = URL(filePath: "/work/other", directoryHint: .isDirectory)
    var cache = LinkedFileCache()

    #expect(cache.index(first, folder: folder).firstLinks == ["/work/app/A.swift": 0])
    #expect(cache.index(revised, folder: folder).firstLinks == ["/work/app/B.swift": 0])
    #expect(cache.index(revised, folder: other).firstLinks == ["/work/other/B.swift": 0])
  }

  @Test func aPromptsImagesJoinTheTurnsGrid() throws {
    let pasted: JSONValue = ["type": "user", "isReplay": true, "uuid": "u-1", "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": [image, ["type": "text", "text": "Which fits?"]]], "parent_tool_use_id": nil]
    let transcript = try transcript([pasted] + shot("s1") + [said("The first."), finished()])

    #expect(shapes(transcript, .images) == ["heading(Which fits?)", "gallery(2)"])
    #expect(shapes(transcript, .files).isEmpty)
  }

  @Test func aTurnsImagesCollectIntoOneGrid() throws {
    let edit = [call("e1", "Edit", ["file_path": "/work/app/A.swift"]), returned("e1", "done", output: ["structuredPatch": patch])]
    let read = [call("r1", "Read", ["file_path": "/work/app/A.swift"]), returned("r1", "a")]
    let transcript = try transcript([prompt("Look")] + shot("s1") + shot("s2") + [said("Again.")] + shot("s3") + read + shot("s4") + edit + shot("s5") + [finished(), prompt("More", at: "10:05:00")] + shot("s6") + [finished()])

    #expect(shapes(transcript, .images) == ["heading(Look)", "gallery(5)", "heading(More)", "gallery(1)"])
    #expect(shapes(transcript, .diffs) == ["heading(Look)", "detail"])
  }

  @Test func theWholeTranscriptIsUnchanged() throws {
    let transcript = try transcript([
      prompt("Fix it"), said("Fixing."),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      finished()
    ])
    var builder = makeBuilder()

    #expect(shapes(transcript, builder: &builder) == ["prompt(Fix it)", "reply(Fixing.)", "tool(Edited A.swift)", "footer(1m 52s)"])
  }
}
