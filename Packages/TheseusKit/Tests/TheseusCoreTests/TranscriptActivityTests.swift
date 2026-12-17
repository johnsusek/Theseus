import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

struct TranscriptActivityTests {
  let patch: JSONValue = [["oldStart": 1, "oldLines": 2, "newStart": 4, "newLines": 3, "lines": [" keep", "-old", "+new", "+more"]]]
  let folder = URL(filePath: "/work/app/", directoryHint: .isDirectory)

  func activity(exists: @escaping (URL) -> Bool = { _ in true }) -> TranscriptBuilder {
    var builder = makeBuilder()
    builder.scope = .activity
    builder.fileExists = exists
    return builder
  }

  func shapes(_ transcript: Transcript, builder: inout TranscriptBuilder, attachedPaths: [String: [String]] = [:]) -> [String] {
    builder.elements(for: TranscriptInput(transcript: transcript, folder: folder, attachedPaths: attachedPaths)).map(\.shape)
  }

  func shapes(_ transcript: Transcript, exists: @escaping (URL) -> Bool = { _ in true }) -> [String] {
    var builder = activity(exists: exists)
    return shapes(transcript, builder: &builder)
  }

  /// The file name, link and line counts heading each edit's diff in `transcript`.
  func diffHeaders(_ transcript: Transcript, exists: @escaping (URL) -> Bool = { _ in true }) -> [(file: String?, link: String?, added: Int, removed: Int)] {
    var builder = activity(exists: exists)
    return builder.elements(for: TranscriptInput(transcript: transcript, folder: folder)).compactMap { element in
      guard case .detail(let blocks) = element.kind, case .diff(_, let file, let link, let added, let removed)? = blocks.first else { return nil }

      return (file, link?.path, added, removed)
    }
  }

  @Test func editsAreTheirDiffsUnderTheFileName() throws {
    let transcript = try transcript([
      prompt("Fix it\nwith care"),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      call("t2", "Write", ["file_path": "/work/app/B.swift"]), returned("t2", "done", output: ["type": "create", "structuredPatch": [], "content": "one\ntwo\n"]),
      finished()
    ])
    let headers = diffHeaders(transcript)

    #expect(shapes(transcript) == ["heading(Fix it)", "detail", "detail"])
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

    #expect(headers.map(\.file) == ["A.swift", nil, "B.swift", "B.swift"])
    #expect(headers.map(\.added) == [4, 2, 2, 2] && headers.map(\.removed) == [2, 1, 1, 1])
  }

  @Test func failedDeniedAndUnfinishedCallsAreLeftOut() throws {
    let transcript = try transcript([
      prompt("Try"),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "String not found", isError: true),
      call("t2", "Edit", ["file_path": "/work/app/A.swift"]), returned("t2", "Denied", isError: true, nonExecution: "user-rejected"),
      call("t3", "Bash", ["command": "make"]),
      finished()
    ])

    #expect(shapes(transcript).isEmpty)
  }

  @Test func readsSearchesAndRepliesListNothing() throws {
    let transcript = try transcript([
      prompt("Look"),
      call("t1", "Read", ["file_path": "/work/app/A.swift"]), returned("t1", "a"),
      call("t2", "Grep", ["pattern": "x"]), returned("t2", "b"),
      said("Nothing to change."),
      finished(),
      prompt("Run it", at: "10:05:00"), call("t3", "Bash", ["command": "make"]), returned("t3", "ok"), finished()
    ])

    #expect(shapes(transcript) == ["heading(Run it)", "tool(Ran a command)"])
  }

  @Test func commandsInARowFoldIntoAClosedGroup() throws {
    let transcript = try transcript([
      prompt("Build"),
      call("t1", "Bash", ["command": "make"]), returned("t1", "ok"),
      said("Next."),
      call("t2", "Bash", ["command": "make test"]), returned("t2", "ok"),
      call("t3", "Read", ["file_path": "/work/app/A.swift"]), returned("t3", "a"),
      call("t4", "Bash", ["command": "make install"]), returned("t4", "ok"),
      call("t5", "Edit", ["file_path": "/work/app/A.swift"]), returned("t5", "done", output: ["structuredPatch": patch]),
      call("t6", "Bash", ["command": "make"]), returned("t6", "ok"),
      finished()
    ])

    #expect(shapes(transcript) == ["heading(Build)", "group(Ran 3 commands)", "detail", "tool(Ran a command)"])
  }

  @Test func diffsKeepOneUnchangedLineAroundEachChange() throws {
    let long: JSONValue = [["oldStart": 10, "oldLines": 8, "newStart": 10, "newLines": 9, "lines": [" a", " b", " c", "-old", "+new", " d", " e", " f", "+g"]]]
    let transcript = try transcript([prompt("Fix"), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": long]), finished()])
    var builder = activity()
    let blocks = builder.elements(for: TranscriptInput(transcript: transcript, folder: folder)).compactMap { element -> [DetailBlock]? in
      if case .detail(let blocks) = element.kind { blocks } else { nil }
    }

    guard case .diff(let lines, _, _, _, _)? = blocks.first?.first else {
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

  @Test func aLinkedFileIsListedOnceAndNotWhenTheConversationTouchedIt() throws {
    let transcript = try transcript([
      prompt("Explain"), said("See [Notes](notes.md) and [A](A.swift)."), finished(),
      prompt("Again", at: "10:05:00"), said("Still [Notes](notes.md)."), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]), finished()
    ])

    #expect(shapes(transcript) == ["heading(Explain)", "tool(Linked notes.md)", "heading(Again)", "detail"])
  }

  @Test func aLaterEditTakesALinkOffAnEarlierTurn() throws {
    let first = [prompt("Explain"), said("See [A](A.swift)."), finished()]
    var builder = activity()

    #expect(shapes(try transcript(first), builder: &builder) == ["heading(Explain)", "tool(Linked A.swift)"])

    let edited = first + [prompt("Fix", at: "10:05:00"), call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]), finished()]
    #expect(shapes(try transcript(edited), builder: &builder) == ["heading(Fix)", "detail"])
  }

  @Test func aPromptWithAnImageGetsAHeadingAndItsAttachments() throws {
    let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]
    let pasted: JSONValue = ["type": "user", "isReplay": true, "uuid": "u-1", "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": [image, ["type": "text", "text": "Which fits?"]]], "parent_tool_use_id": nil]

    #expect(shapes(try transcript([pasted, said("The first."), finished()])) == ["heading(Which fits?)", "attachments(+1 images)"])
  }

  @Test func imageCallsInARowFoldIntoAGroupUntilSomethingComesBetween() throws {
    let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]

    func shot(_ id: String) -> [JSONValue] {
      let result: JSONValue = ["type": "user", "uuid": .string("r-" + id), "timestamp": "2026-11-20T10:00:02.000Z", "message": ["content": [["type": "tool_result", "tool_use_id": .string(id), "content": [image]]]], "parent_tool_use_id": nil]
      return [call(id, "mcp__burner__shot"), result]
    }

    let transcript = try transcript([prompt("Look")] + shot("s1") + shot("s2") + shot("s3") + [said("Again.")] + shot("s4") + [call("r1", "Read", ["file_path": "/work/app/A.swift"]), returned("r1", "a")] + shot("s5") + shot("s6") + [finished()])
    var builder = activity()
    let elements = builder.elements(for: TranscriptInput(transcript: transcript, folder: folder))

    #expect(elements.count == 4)
    guard elements.count == 4, case .group(let first) = elements[1].kind, case .tool(let lone) = elements[2].kind, case .group(let last) = elements[3].kind else {
      Issue.record("Expected a heading, a group, a row and a group")
      return
    }

    #expect(first.thumbnails.count == 3)
    #expect(lone.thumbnails.count == 1)
    #expect(last.thumbnails.count == 2)
  }

  @Test func userCommandsAreListedUnderTheirCommand() throws {
    #expect(shapes(try transcript([prompt("<bash-input>ls</bash-input><bash-stdout>a</bash-stdout>"), finished()])) == ["heading(ls)", "shell(ls | a)"])
  }

  @Test func conversationScopeIsUnchanged() throws {
    let transcript = try transcript([
      prompt("Fix it"), said("Fixing."),
      call("t1", "Edit", ["file_path": "/work/app/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      finished()
    ])
    var builder = makeBuilder()

    #expect(shapes(transcript, builder: &builder) == ["prompt(Fix it)", "reply(Fixing.)", "tool(Edited A.swift)", "footer(1m 52s)"])
  }
}
