import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
import TheseusCore

struct TranscriptBuilderTests {
  let patch: JSONValue = [["oldStart": 1, "oldLines": 2, "newStart": 1, "newLines": 3, "lines": [" keep", "-old", "+new", "+more"]]]

  func shapes(_ transcript: Transcript, streaming: [StreamingMessage.Block] = [], isLive: Bool = false, change: (inout TranscriptBuilder) -> Void = { _ in }) -> [String] {
    var builder = makeBuilder()
    change(&builder)
    return builder.elements(for: TranscriptInput(transcript: transcript, streaming: streaming, isLive: isLive)).map(\.shape)
  }

  @Test func streamingSuffixMatchesAFullBuild() throws {
    let past = [prompt("Earlier"), said("An earlier reply."), finished()]
    let frames = past + [prompt("Now", at: "10:05:00"), said("Starting.")]

    for transcript in [try transcript(past), try transcript(frames), Transcript()] {
      var builder = makeBuilder()
      var input = TranscriptInput(transcript: transcript, isLive: true, sent: [SentPrompt(uuid: "queued", text: "Next")])
      let original = builder.elements(for: input)

      for blocks: [StreamingMessage.Block] in [[.text("Partial")], [.text("Partial reply"), .thinking("Next")], []] {
        input.streaming = blocks
        let tail = try #require(builder.streamingElements(for: input))
        var fresh = makeBuilder()

        #expect(Array(original.prefix(tail.start)) + tail.elements == fresh.elements(for: input))
      }
    }
  }

  @Test func backfillingEarlierTurnsKeepsStreamingOffsetsAndMatchesAFullBuild() throws {
    let transcript = try transcript([
      prompt("First", at: "10:00:00"), said("One."), finished(),
      prompt("Second", at: "10:05:00"), said("Two."), finished(),
      prompt("Third", at: "10:10:00"), said("Three.")
    ])
    var input = TranscriptInput(transcript: transcript, isLive: true)
    var builder = makeBuilder()
    var shown = builder.elements(for: input, startingAt: 2)
    #expect(shown.map(\.shape) == ["prompt(Third)", "reply(Three.)"])
    #expect(builder.unloadedTurnCount == 2)

    shown.insert(contentsOf: builder.earlierElements(1, for: input), at: 0)
    #expect(builder.unloadedTurnCount == 1)
    input.streaming = [.text("Streaming")]
    let tail = try #require(builder.streamingElements(for: input))
    shown.replaceSubrange(tail.start..., with: tail.elements)
    shown.insert(contentsOf: builder.earlierElements(1, for: input), at: 0)
    #expect(builder.unloadedTurnCount == 0)
    var fresh = makeBuilder()
    #expect(shown == fresh.elements(for: input))
  }

  @Test func middleWindowCanGrowInBothDirectionsBeforeShowingStreaming() throws {
    let transcript = try transcript([
      prompt("First", at: "10:00:00"), said("One."), finished(),
      prompt("Second", at: "10:05:00"), said("Two."), finished(),
      prompt("Third", at: "10:10:00"), said("Three.")
    ])
    let input = TranscriptInput(transcript: transcript, streaming: [.text("Streaming")], isLive: true, sent: [SentPrompt(uuid: "queued", text: "Next")])

    for level in [TranscriptLevel.normal, .verbose, .everything] {
      var builder = makeBuilder()
      builder.level = level
      var shown = builder.elements(for: input, startingAt: 1, endingBefore: 2)
      #expect(shown.allSatisfy { $0.turn == transcript.turns[1].id })
      #expect(builder.streamingElements(for: input)?.elements.isEmpty == true)
      shown.insert(contentsOf: builder.earlierElements(1, for: input), at: 0)
      let extensionResult = builder.laterElements(for: input, endingBefore: 3)
      let later = try #require(extensionResult)
      #expect(later.start == shown.count)
      shown.append(contentsOf: later.elements)

      var fresh = makeBuilder()
      fresh.level = level
      #expect(shown == fresh.elements(for: input))
    }
  }

  @Test func renderBatchStopsAtALargeTurnAndAlwaysMakesProgress() throws {
    let transcript = try transcript([
      prompt("First", at: "10:00:00"), said("Small."), finished(),
      prompt("Second", at: "10:05:00"), said(String(repeating: "long output ", count: 10_000)), finished(),
      prompt("Third", at: "10:10:00"), said("Small again.")
    ])
    #expect(TranscriptRenderWindow.batchCount(in: transcript, indices: 0..<3, limit: 16) == 1)
    #expect(TranscriptRenderWindow.batchCount(in: transcript, indices: 1..<3, limit: 16) == 1)
    #expect(TranscriptRenderWindow.batchCount(in: transcript, indices: (0..<3).reversed(), limit: 16) == 1)
  }

  @Test func streamingRepliesRespectDisclosureChangesAfterCaching() throws {
    let reply = "Before.\n\n<details><summary>More</summary>Hidden.</details>"
    let transcript = try transcript([prompt("Go"), said(reply)])
    var input = TranscriptInput(transcript: transcript, isLive: true)
    var builder = makeBuilder()
    let original = try #require(builder.elements(for: input).first { $0.source == reply })
    #expect(!original.shape.contains("Hidden."))

    var expanded = builder
    expanded.toggle("\(original.id)/details0")
    #expect(expanded.elements(for: input).first { $0.id == original.id }?.shape.contains("Hidden.") == true)

    input.streaming = [.text("Next")]
    let tail = try #require(builder.streamingElements(for: input))
    #expect(tail.elements.first { $0.id == original.id } == original)
    #expect(tail.elements.contains { $0.shape == "reply(Next)" })
  }

  @Test func streamingOpeningPromptKeepsAttachmentsAndCanExpand() throws {
    let transcript = try transcript([prompt("Notes.txt\n\nRead this"), said("Reading.")])
    let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
    var input = TranscriptInput(transcript: transcript, isLive: true, folder: folder, attachedPaths: ["u-10:00:00": ["Notes.txt"]])
    var builder = makeBuilder()
    let original = try #require(builder.elements(for: input).first)
    input.streaming = [.text("Next")]
    #expect(builder.streamingElements(for: input)?.elements.first == original)

    builder.toggle("\(original.id)/more")
    let expanded = try #require(builder.streamingElements(for: input)?.elements.first)
    guard case .prompt(let text, _, let files, _, let isExpanded) = expanded.kind else {
      Issue.record("Expected the opening prompt")
      return
    }

    #expect(text == "Read this")
    #expect(files == [folder.appending(path: "Notes.txt")])
    #expect(isExpanded)
  }

  @Test func streamingGroupsFollowActivityAndDisclosureChanges() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("first", "Read", ["file_path": "/tmp/first"]), returned("first", "Contents"),
      call("second", "Read", ["file_path": "/tmp/second"]), returned("second", "Contents")
    ])
    let activity = Activity(text: "Reading", since: .now)
    var input = TranscriptInput(transcript: transcript, isLive: true, activity: activity)
    var builder = makeBuilder()
    let original = builder.elements(for: input)
    #expect(original.map(\.shape) == ["prompt(Go)", "live(Reading)"])

    let streamed: [[StreamingMessage.Block]] = [
      [.text("Reviewing")], [.text("Reviewing the files")],
      [.toolUse(id: "third", name: "Read", partialInput: "{\"file_path\":\"/tmp/third\"}")],
      [.text("Finished reading")], []
    ]

    for blocks in streamed {
      input.streaming = blocks
      let tail = try #require(builder.streamingElements(for: input))
      var fresh = makeBuilder()
      #expect(tail.elements == fresh.elements(for: input))
    }

    builder.toggle("group/first")
    builder.toggle("first")
    var fresh = makeBuilder()
    fresh.toggle("group/first")
    fresh.toggle("first")
    let expanded = try #require(builder.streamingElements(for: input)?.elements)
    #expect(expanded.contains { $0.id == "first/detail" })
    #expect(expanded == fresh.elements(for: input))
  }

  @Test func turnReadsPromptReplyToolsAndFooter() throws {
    let transcript = try transcript([
      prompt("Add dates"),
      said("Reading first."),
      call("t1", "Read", ["file_path": "/tmp/A.swift"]), returned("t1", "a"),
      call("t2", "Read", ["file_path": "/tmp/B.swift"]), returned("t2", "b"),
      call("t3", "Bash", ["command": "swift test"]), returned("t3", "ok"),
      call("t4", "Bash", ["command": "swift build"]), returned("t4", "error", isError: true),
      call("t5", "Edit", ["file_path": "/tmp/A.swift"]), returned("t5", "done", output: ["structuredPatch": patch]),
      said("Done."),
      finished()
    ])

    #expect(shapes(transcript) == [
      "prompt(Add dates)", "reply(Reading first.)", "group(Read 2 files, ran 2 commands, edited a file, 1 failed)", "reply(Done.)", "footer(1m 52s)"
    ])
  }

  @Test func promptImagesShowAlsoWithoutText() throws {
    let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]
    func pasted(_ content: [JSONValue], at time: String) -> JSONValue {
      ["type": "user", "isReplay": true, "uuid": .string("u-" + time), "timestamp": .string("2026-11-20T\(time).000Z"), "message": ["content": .array(content)], "parent_tool_use_id": nil]
    }

    let shown = shapes(try transcript([
      pasted([image, image, ["type": "text", "text": "Which fits?"]], at: "10:00:00"), said("The first."), finished(),
      pasted([image], at: "10:05:00"), said("A gradient."), finished()
    ]))

    #expect(shown == ["prompt(Which fits? +2 images)", "reply(The first.)", "footer(1m 52s)", "prompt( +1 images)", "reply(A gradient.)", "footer(1m 52s)"])
  }

  @Test func pastedTextLosesItsWrapper() throws {
    let text = "clean these up:\n\n<pasted_content id=\"2bf1\">\n* Forks\n</pasted_content id=\"2bf1\">\n<pasted_content>Old</pasted_content>"

    #expect(shapes(try transcript([prompt(text), said("Done."), finished()])).first == "prompt(clean these up:\n\n* Forks\nOld)")
  }

  @Test func sentPromptShowsItsAttachmentsUntilEchoed() {
    var image = PromptAttachment(url: URL(filePath: "/tmp/missing.png"))
    image.content = .image(Data([1]), mediaType: "image/png")
    let prompt = SentPrompt(uuid: "s1", text: "Which?", attachments: [image, PromptAttachment(url: URL(filePath: "/work/app/notes.txt"))])
    var builder = makeBuilder()
    let shown = builder.elements(for: TranscriptInput(sent: [prompt], folder: URL(filePath: "/work/app/", directoryHint: .isDirectory)))

    #expect(shown.map(\.shape) == ["prompt(Which? +1 images +notes.txt)"])

    guard case .prompt(_, _, _, let source, _) = shown.first?.kind else { return }

    #expect(source == "notes.txt\n\nWhich?")
  }

  @Test func promptShowsFilesOnlyWhenItWasSentWithThem() throws {
    var builder = makeBuilder()
    let text = "Sources/A.swift \"/elsewhere/My notes.txt\"\n\nCompare these"
    let echoed = try transcript([
      prompt(text), said("Alike."), finished(),
      prompt(text, at: "10:05:00"), said("Typed."), prompt("/tmp\n\nAnd this", at: "10:05:30"), said("Looking."), prompt("/tmp", at: "10:05:40"), said("A folder."), finished()
    ])
    let attachedPaths = ["u-10:00:00": ["Sources/A.swift", "/elsewhere/My notes.txt"], "u-10:05:30": ["/tmp"]]
    let prompts = builder.elements(for: TranscriptInput(transcript: echoed, folder: URL(filePath: "/work/app/", directoryHint: .isDirectory), attachedPaths: attachedPaths)).filter { $0.shape.hasPrefix("prompt") }

    #expect(prompts.map(\.shape) == ["prompt(Compare these +A.swift +My notes.txt)", "prompt(\(text))", "prompt(And this +tmp)", "prompt(/tmp)"])

    guard case .prompt(_, _, let files, let source, _) = prompts.first?.kind else { return }

    #expect(files.map(\.path) == ["/work/app/Sources/A.swift", "/elsewhere/My notes.txt"])
    #expect(source == text)
  }

  @Test func compactionLeavesAMarker() throws {
    let boundary: JSONValue = ["type": "system", "subtype": "compact_boundary", "uuid": "c1", "compact_metadata": ["trigger": "manual", "pre_tokens": 182000]]
    let auto: JSONValue = ["type": "system", "subtype": "compact_boundary", "uuid": "c2", "compact_metadata": ["trigger": "auto"]]
    let shown = shapes(try transcript([prompt("/compact"), boundary, finished(), prompt("Go on", at: "10:05:00"), auto, said("Going."), finished()]))

    #expect(shown == [
      "prompt(/compact)", "notice(arrow.down.right.and.arrow.up.left, Conversation compacted)", "footer(1m 52s)",
      "prompt(Go on)", "notice(arrow.down.right.and.arrow.up.left, Conversation compacted automatically)", "reply(Going.)", "footer(1m 52s)"
    ])
  }

  @Test func limitMessageShowsAsNotice() throws {
    let limit: JSONValue = ["type": "assistant", "uuid": "l1", "error": "rate_limit", "message": ["id": "m", "model": "<synthetic>", "content": [["type": "text", "text": "You've hit your session limit \u{00B7} resets 7:10pm (America/New_York)"]]], "parent_tool_use_id": nil]
    let shown = shapes(try transcript([prompt("Go"), said("Starting."), limit, finished()]))

    #expect(shown.contains("reply(Starting.)"))
    #expect(shown.contains("notice(hourglass, You've hit your session limit \u{00B7} resets 7:10pm (America/New_York))"))
  }

  @Test func noRouteErrorNamesLocalNetworkOnlyForALocalServer() throws {
    let text = "API Error: No internet route \u{2014} check your connection or VPN (EHOSTUNREACH)"
    let error: JSONValue = ["type": "assistant", "uuid": "e1", "error": "server_error", "message": ["id": "m", "model": "<synthetic>", "content": [["type": "text", "text": .string(text)]]], "parent_tool_use_id": nil]
    let frames = try transcript([prompt("Go"), error, finished()])
    var input = TranscriptInput(transcript: frames)
    input.isOnLocalNetwork = true
    var builder = makeBuilder()
    let local = builder.elements(for: input).map(\.shape)

    #expect(local.contains("notice(network.slash, Can't reach the model server. Allow Theseus in System Settings \u{203A} Privacy & Security \u{203A} Local Network., x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork)"))
    #expect(shapes(frames).contains("warning(exclamationmark.triangle.fill, \(text))"))
  }

  @Test func commandTagsReadAsTypedAndNotificationsHide() throws {
    let command = "<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>"
    let notification = "<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n<summary>Background command done</summary>\n</task-notification>"
    let shown = shapes(try transcript([
      prompt(command), finished(), prompt("<local-command-stdout>Set model to opus</local-command-stdout>", at: "10:05:00"), finished(),
      prompt("Go", at: "10:06:00"), said("Running."), prompt(notification, at: "10:06:30"), said("Done."), finished()
    ]))

    #expect(shown.contains("prompt(/model opus)"))
    #expect(shown.contains("notice(terminal, Set model to opus)"))
    #expect(!shown.contains { $0.contains("<") })
  }

  @Test func wrapUpBecomesACardAfterTheTurnsReplies() throws {
    let wrapUp: JSONValue = ["recap": "Preview added.", "ask": "Commit it?", "actions": ["Commit", "Not yet", "Later"]]
    let frames = [prompt("Add a preview"), call("t1", ToolName.wrapUp, wrapUp), returned("t1", "Shown."), said("Added the preview."), finished()]
    var builder = makeBuilder()
    let open = builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true)).map(\.shape)
    let answered = builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true, sent: [SentPrompt(uuid: "u", text: "Commit")])).map(\.shape)

    #expect(open == ["prompt(Add a preview)", "reply(Added the preview.)", "next(Preview added. | Commit it? [\"Commit\", \"Not yet\"])", "footer(1m 52s)"])
    #expect(!answered.contains { $0.hasPrefix("next(") })

    let desktop: JSONValue = ["recap": "Done.", "ask": "Commit?", "actions": [["label": "Commit", "action": "commit"]]]
    let desktopFrames = [prompt("Go"), call("t1", "mcp__ccd_turn__update_plan", ["items": []]), returned("t1", "ok"), call("t2", "mcp__ccd_turn__wrap_up", desktop), returned("t2", "ok"), finished()]
    #expect(shapes(try transcript(desktopFrames)) == ["prompt(Go)", "next(Done. | Commit? [\"Commit\"])", "footer(1m 52s)"])

    let unlabeled: JSONValue = ["recap": "Done.", "ask": "Commit?", "actions": [["action": "commit"], ["action": "archive"]]]
    #expect(shapes(try transcript([prompt("Go"), call("t1", "mcp__ccd_turn__wrap_up", unlabeled), returned("t1", "ok"), finished()])).contains("next(Done. | Commit? [\"Commit changes\"])"))

    // A recap alone draws no box.
    #expect(!shapes(try transcript([prompt("Go"), call("t1", "mcp__ccd_turn__wrap_up", ["recap": "Done."]), returned("t1", "ok"), finished()])).contains { $0.hasPrefix("next(") })
    #expect(!shapes(try transcript([prompt("Go"), call("t1", ToolName.wrapUp, ["recap": "Done."]), returned("t1", "ok"), finished()])).contains { $0.hasPrefix("next(") })
  }

  @Test func onlyTheLastTurnShowsItsRecap() throws {
    let wrapUp: JSONValue = ["recap": "Done.", "ask": "Push?", "actions": ["Push"]]
    let shown = shapes(try transcript([prompt("One"), call("t1", ToolName.wrapUp, wrapUp), returned("t1", "Shown."), finished(), prompt("Two", at: "10:05:00"), said("Ok."), finished()]))

    #expect(!shown.contains { $0.hasPrefix("next(") })
    #expect(!shown.contains { $0.hasPrefix("tool(") })
  }

    @Test func stoppedTurnSaysSoInItsFooter() throws {
    let interrupted: JSONValue = ["type": "user", "uuid": "i1", "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]], "parent_tool_use_id": nil]
    var builder = makeBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript([prompt("Go"), said("Half a"), interrupted, finished()])))

    guard case .footer(let text) = elements.last?.kind else { return #expect(Bool(false), "The footer is missing") }

    #expect(text.text.hasSuffix(" \u{B7} Stopped"))
  }

  @Test func sentPromptsShowAfterTheRunningTurn() throws {
    var builder = makeBuilder()
    let running = try transcript([prompt("First"), said("Working.")])
    let elements = builder.elements(for: TranscriptInput(transcript: running, isLive: true, sent: [SentPrompt(uuid: "q", text: "Queued")]))

    #expect(elements.map(\.shape) == ["prompt(First)", "reply(Working.)", "prompt(Queued)", "sendNow"])
    #expect(elements.last?.id == "sendNow")
  }

  @Test func footerGivesTheStartAndTheDuration() throws {
    var builder = makeBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript([prompt("Go", at: "14:14:00"), said("Done."), said("Also this."), finished()])))

    guard case .footer(let footer) = elements.last?.kind else { return #expect(Bool(false), "The footer is missing") }

    let text = footer.text
    #expect(footer.replies == "Done.\n\nAlso this.")
    #expect(Set(elements.map(\.turn)) == [elements[0].turn] && elements[0].turn != nil)
    #expect(text.hasPrefix("Nov 20"))
    #expect(text.contains("2:14"))
    #expect(text.hasSuffix(" \u{B7} 1m 52s"))
  }

  @Test func rowsCarryStateCountsAndCopyText() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Edit", ["file_path": "/tmp/A.swift"], at: "10:00:01"), returned("t1", "done", output: ["structuredPatch": patch], at: "10:00:03"),
      call("t2", "Bash", ["command": "swift build"]), returned("t2", "error", isError: true),
      call("t3", "Bash", ["command": "sleep 60"]),
      call("t4", "Write", ["file_path": "/tmp/B.swift"]), returned("t4", "The user denied this request.", isError: true, nonExecution: "permission-rule"),
      call("t5", "Edit", ["file_path": "/tmp/C.swift"]), returned("t5", "<tool_use_error>String to replace not found in file.</tool_use_error>", isError: true)
    ])
    var builder = makeBuilder()
    builder.toggle("group/t1")
    builder.toggle("group/t4")
    let rows = builder.elements(for: TranscriptInput(transcript: transcript, pending: [PendingRequest(requestId: "r1", toolUseId: "t3")], isLive: true)).compactMap { element -> ToolRow? in
      if case .tool(let row) = element.kind { row } else { nil }
    }

    #expect(rows.map(\.state) == [.completed, .failed, .waiting, .notDone, .notDone])
    #expect(rows.map(\.verb) == ["Edited", "Ran", "Running", "Could not create", "Could not edit"])
    #expect(rows.map(\.note) == ["", "", "", "Denied", ""])
    #expect(rows[0].added == 2 && rows[0].removed == 1)
    #expect(rows[0].copy == CopySource(title: "Copy Path", text: "/tmp/A.swift"))
    #expect(rows[0].tooltip == "/tmp/A.swift\n2.0s")
    #expect(rows[2].copy == CopySource(title: "Copy Command", text: "sleep 60"))
  }

  /// The CLI says why a call did not run in `non_execution_kind`; a stop while the call ran shares `user-rejected` with a refusal.
  @Test func refusedCallsShowTheirStateInsteadOfTheHarnessText() throws {
    let denied = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed."
    let reason = "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). To tell you how to proceed, the user said:\nUse the other folder"
    let stopped = denied + " Correction to the text above: this call was stopped while running, not refused before it ran."
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Bash", ["command": "rm -rf build"]), returned("t1", denied, isError: true, nonExecution: "user-rejected"),
      call("t2", "Bash", ["command": "rm -rf dist"]), returned("t2", reason, isError: true, nonExecution: "user-rejected"),
      call("t3", "Bash", ["command": "sleep 60"]), returned("t3", stopped, isError: true, nonExecution: "user-rejected"),
      call("t4", "Bash", ["command": "make"]), returned("t4", "The tool call was interrupted before a result was received.", isError: true, nonExecution: "interrupted"),
      call("t5", "Bash", ["command": "rm -rf /"]), returned("t5", "Permission for this action was denied by the Claude Code auto mode classifier.", isError: true, nonExecution: "automode-blocked"),
      call("t6", "Bash", ["command": "false"]), returned("t6", "Exit code 1", isError: true)
    ])
    var builder = makeBuilder()
    ["group/t1", "t1", "t2", "t3", "t4", "t5", "t6"].forEach { builder.toggle($0) }
    let elements = builder.elements(for: TranscriptInput(transcript: transcript))
    let rows = elements.compactMap { element -> ToolRow? in
      if case .tool(let row) = element.kind { row } else { nil }
    }
    let details = elements.compactMap { element -> [DetailBlock]? in
      if case .detail(let blocks) = element.kind { blocks } else { nil }
    }

    #expect(rows.map(\.state) == [.notDone, .notDone, .stopped, .stopped, .notDone, .failed])
    #expect(rows.map(\.note) == ["Denied", "Denied", "", "", "Denied", ""])
    #expect(details.allSatisfy { blocks in !blocks.contains { "\($0)".contains("doesn't want to proceed") || "\($0)".contains("auto mode") || "\($0)".contains("interrupted") } })
    #expect(details.contains { blocks in blocks.contains { "\($0)".contains("Exit code 1") } })
    #expect(details.contains { $0.contains(.report("Use the other folder")) })
  }

  @Test func forkPointsEndBeforeAndAfterATurn() throws {
    let transcript = try transcript([
      prompt("One"), said("First.", uuid: "a1"), finished(),
      prompt("Two", at: "10:01:00"), call("t1", "Read", ["file_path": "/tmp/A.swift"]), returned("t1", "a"), said("Second.", uuid: "a2"), finished(),
      prompt("Three", at: "10:02:00")
    ])
    let ids = transcript.turns.map(\.id)

    #expect(transcript.forkPoints(of: ids[0]) == (nil, "a1"))
    #expect(transcript.forkPoints(of: ids[1]) == ("a1", "a2"))
    #expect(transcript.forkPoints(of: ids[2]) == (nil, nil))
  }

  @Test func versionsMenuSitsOverAPromptSentAgain() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "builder-versions-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let ids = (1...6).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
    let prompt = { (id: String, parent: String?, text: String) -> JSONValue in
      ["type": "user", "uuid": .string(id), "parentUuid": parent.map(JSONValue.string) ?? .null, "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": .string(text)]]
    }
    let reply = { (id: String, parent: String, text: String) -> JSONValue in
      ["type": "assistant", "uuid": .string(id), "parentUuid": .string(parent), "message": ["id": .string(id), "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": .string(text)]]]]
    }
    let lines = [prompt(ids[0], nil, "First"), reply(ids[1], ids[0], "One"), prompt(ids[2], ids[1], "Second"), reply(ids[3], ids[2], "Two"), prompt(ids[4], ids[1], "Third"), reply(ids[5], ids[4], "Three")]
    let file = directory.appending(path: "session.jsonl")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try lines.map { String(decoding: try $0.encoded(), as: UTF8.self) + "\n" }.joined().write(to: file, atomically: true, encoding: .utf8)

    let shown = shapes(try Transcript(contentsOf: file))
    #expect(shown.filter { $0.hasPrefix("versions") } == ["versions(2 of 2)"])
    #expect(shown.firstIndex(of: "versions(2 of 2)").map { shown[$0 + 1].hasPrefix("prompt(Third") } == true)
  }

  @Test func expandedGroupListsItsRowsInABox() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Read", ["file_path": "/tmp/A.swift"]), returned("t1", "a"),
      call("t2", "Bash", ["command": "swift test"]), returned("t2", "6 tests passed")
    ])
    var builder = makeBuilder()
    builder.toggle("group/t1")
    builder.toggle("t2")
    let elements = builder.elements(for: TranscriptInput(transcript: transcript))

    #expect(elements.map(\.shape) == ["prompt(Go)", "group(Read A.swift, ran a command)", "tool(Read A.swift)", "tool(Ran swift test)", "detail"])
    #expect(elements.map(\.box) == [nil, nil, BoxSlot(isFirst: true), BoxSlot(), BoxSlot(isLast: true)])
    #expect(elements[4].kind == .detail([.command("$ swift test"), .output("6 tests passed", language: "output")]))

    builder.toggle("group/t1")
    #expect(builder.elements(for: TranscriptInput(transcript: transcript)).count == 2)
  }

  @Test func detailsLeaveOutTagsMeantForClaude() throws {
    let polled = "<retrieval_status>success</retrieval_status>\n\n<task_id>a1</task_id>\n\n<task_type>local_agent</task_type>\n\n<status>completed</status>\n\n<output>\nThe report.\n</output>"
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "TaskOutput", ["task_id": "a1"]), returned("t1", polled),
      call("t2", "Bash", ["command": "curl example.com"]), returned("t2", "403\n<sandbox_violations>\nexample.com denied\n</sandbox_violations>"),
      call("t3", "mcp__terminal__run_in_terminal", ["command": "npm run dev"]), returned("t3", "Started in tab 1.")
    ])
    var builder = makeBuilder()
    ["group/t1", "t1", "t2", "t3"].forEach { builder.toggle($0) }
    let elements = builder.elements(for: TranscriptInput(transcript: transcript))
    let details = elements.compactMap { element -> [DetailBlock]? in
      if case .detail(let blocks) = element.kind { blocks } else { nil }
    }

    #expect(elements.contains { if case .tool(let row) = $0.kind { row.verb == "Read task output" && row.note == "completed" } else { false } })
    #expect(details[0] == [.output("The report.", language: codeLanguage(ofOutput: "The report."))])
    #expect(details[1] == [.command("$ curl example.com"), .output("403", language: "output")])
    #expect(details[2].first == .command("$ npm run dev"))
  }

  @Test(arguments: [
    ("CustomTool", true),
    ("mcp__computer-use__computer", true),
    ("mcp__computer-use__app_menu", true),
    ("Read", false)
  ])
  func rawInputUsesTheToolPhraseSetting(_ name: String, _ showsRawInput: Bool) throws {
    let transcript = try transcript([prompt("Go"), call("tool", name, ["marker": "argument"]), returned("tool", "Done")])
    var builder = makeBuilder()
    builder.toggle("group/tool")
    builder.toggle("tool")

    let details = builder.elements(for: TranscriptInput(transcript: transcript)).flatMap { element -> [DetailBlock] in
      guard case .detail(let blocks) = element.kind else { return [] }

      return blocks
    }

    #expect(details.contains(.output("Done", language: "output")))
    #expect(details.contains { block in
      guard case .output(let text, "json") = block else { return false }

      return text.contains("argument")
    } == showsRawInput)
  }

  @Test func forkShowsOnlyItsDirective() throws {
    let shown = shapes(try transcript([prompt("<fork-boilerplate>\nYou are a fork.\n</fork-boilerplate>\n\nYour directive: Fix the footer"), said("Done."), finished()]))

    #expect(shown.first == "prompt(Fix the footer)")
  }

  @Test func levelsOpenRowsWithRowsOfTheirOwnThenEveryRow() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Read", ["file_path": "/tmp/A.swift"]), returned("t1", "a"),
      call("t2", "Bash", ["command": "swift test"]), returned("t2", "6 tests passed"),
      said("Next."),
      call("t3", "Bash", ["command": "ls"]), returned("t3", "a")
    ])
    var builder = makeBuilder()
    func shown() -> [String] { builder.elements(for: TranscriptInput(transcript: transcript)).map(\.shape) }
    func notes() -> [String] {
      builder.elements(for: TranscriptInput(transcript: transcript)).compactMap { element in
        if case .tool(let row) = element.kind { row.note } else { nil }
      }
    }

    #expect(shown() == ["prompt(Go)", "group(Read A.swift, ran a command)", "reply(Next.)", "tool(Ran a command)"])

    builder.level = .verbose
    #expect(shown() == ["prompt(Go)", "group(Read A.swift, ran a command)", "tool(Read A.swift)", "tool(Ran swift test)", "reply(Next.)", "tool(Ran a command)"])
    #expect(notes() == ["", "", ""])

    builder.toggle("group/t1")
    builder.toggle("t3")
    #expect(shown() == ["prompt(Go)", "group(Read A.swift, ran a command)", "reply(Next.)", "tool(Ran a command)", "detail"])

    builder.level = .everything
    #expect(shown() == ["prompt(Go)", "group(Read A.swift, ran a command)", "tool(Read A.swift)", "detail", "tool(Ran swift test)", "detail", "reply(Next.)", "tool(Ran a command)", "detail"])
    #expect(notes() == ["1.0s", "1.0s", "1.0s"])

    builder.toggle("t2")
    #expect(shown() == ["prompt(Go)", "group(Read A.swift, ran a command)", "tool(Read A.swift)", "detail", "tool(Ran swift test)", "reply(Next.)", "tool(Ran a command)", "detail"])
  }

  @Test func detailShowsPatchesAndCapsLongOutput() throws {
    let output = (1...40).map { "line \($0)" }.joined(separator: "\n")
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Edit", ["file_path": "/tmp/A.swift"]), returned("t1", "done", output: ["structuredPatch": patch]),
      said("Next."),
      call("t2", "Write", ["file_path": "/tmp/B.swift"]), returned("t2", "done", output: ["type": "create", "content": "one\ntwo\n", "structuredPatch": []]),
      said("Next."),
      call("t3", "Bash", ["command": "seq 40"]), returned("t3", output)
    ])
    var builder = makeBuilder()
    builder.level = .everything

    func details() -> [[DetailBlock]] {
      builder.elements(for: TranscriptInput(transcript: transcript)).compactMap { element in
        if case .detail(let blocks) = element.kind { blocks } else { nil }
      }
    }

    #expect(details()[0] == [.diff(["@@ -1,2 +1,3 @@", " keep", "-old", "+new", "+more"], file: "A.swift")])
    #expect(details()[1] == [.diff(["+one", "+two"], file: "B.swift")])
    #expect(details()[2] == [.command("$ seq 40"), .output((1...16).map { "line \($0)" }.joined(separator: "\n"), language: "output"), .more(id: "t3/more", hidden: 24)])

    builder.toggle("t3/more")
    #expect(details()[2] == [.command("$ seq 40"), .output(output, language: "output"), .less(id: "t3/more")])
  }

  @Test func keptRowsFollowTheirCallsResult() throws {
    let running = [prompt("Go"), call("t1", "Bash", ["command": "seq 2"])]
    var builder = makeBuilder()
    builder.level = .everything

    func details(_ frames: [JSONValue]) throws -> [[DetailBlock]] {
      builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true)).compactMap { element in
        if case .detail(let blocks) = element.kind { blocks } else { nil }
      }
    }

    #expect(try details(running) == [[.command("$ seq 2")]])
    #expect(try details(running + [returned("t1", "1\n2")]) == [[.command("$ seq 2"), .output("1\n2", language: "output")]])
  }

  @Test func streamedBlocksKeepTheirPlaceWhenTheirFrameArrives() throws {
    let frames = [prompt("Go"), said("First.")]
    var builder = makeBuilder()
    let streaming = builder.elements(for: TranscriptInput(transcript: try transcript(frames), streaming: [.text("Second, still "), .toolUse(id: "t1", name: "Bash", partialInput: "{\"comm")], isLive: true))
    let grown = builder.elements(for: TranscriptInput(transcript: try transcript(frames), streaming: [.text("Second, still coming."), .toolUse(id: "t1", name: "Bash", partialInput: "{\"comm")], isLive: true))
    let committed = builder.elements(for: TranscriptInput(transcript: try transcript(frames + [said("Second, still coming.")]), streaming: [.toolUse(id: "t1", name: "Bash", partialInput: "{\"comm")], isLive: true))

    #expect(streaming.map(\.shape) == ["prompt(Go)", "reply(First.)", "reply(Second, still)", "tool(Running)"])
    #expect(elementEdits(from: streaming, to: grown) == [ElementEdit(old: 2..<3, new: 2..<3)])
    #expect(elementEdits(from: grown, to: committed).isEmpty)
  }

  @Test func thinkingWithTextShows() throws {
    let transcript = try transcript([prompt("Go"), thought("Weighing it."), thought(""), said("Answer.")])

    #expect(shapes(transcript) == ["prompt(Go)", "thought(Weighing it.)", "reply(Answer.)"])
    #expect(shapes(transcript, streaming: [.thinking("Hmm")], isLive: true) == ["prompt(Go)", "thought(Weighing it.)", "reply(Answer.)", "thought(Hmm)"])
  }

  @Test func activityFollowsTheRunningTurnBeforeQueuedPrompts() throws {
    let transcript = try transcript([prompt("Go"), said("Looking.")])
    var builder = makeBuilder()
    let input = TranscriptInput(transcript: transcript, isLive: true, sent: [SentPrompt(uuid: "u1", text: "Next")], activity: Activity(text: "Thinking", since: .now))

    #expect(builder.elements(for: input).map(\.shape) == ["prompt(Go)", "reply(Looking.)", "activity(Thinking)", "prompt(Next)", "sendNow"])
  }

  @Test func activityFollowsAFirstPromptNotEchoedYet() throws {
    var builder = makeBuilder()
    let input = TranscriptInput(isLive: true, sent: [SentPrompt(uuid: "u1", text: "Go")], activity: Activity(text: "Thinking", since: .now))

    #expect(builder.elements(for: input).map(\.shape) == ["prompt(Go)", "activity(Thinking)"])

    let opened = try transcript([["type": "system", "subtype": "init", "uuid": "i1", "session_id": "s", "cwd": "/tmp", "model": "x", "permissionMode": "default", "tools": [], "mcp_servers": [], "slash_commands": [], "output_style": "default", "apiKeySource": "none", "claude_code_version": "2"]])
    #expect(builder.elements(for: TranscriptInput(transcript: opened, isLive: true, sent: input.sent, activity: input.activity)).map(\.shape) == ["prompt(Go)", "activity(Thinking)"])
  }

  @Test func permissionCardSitsUnderItsCallOrLast() throws {
    let transcript = try transcript([prompt("Go"), call("t1", "Bash", ["command": "rm -rf build"]), call("t2", "Read", ["file_path": "/tmp/a"])])
    var builder = makeBuilder()
    let pending = [PendingRequest(requestId: "r1", toolUseId: "t1"), PendingRequest(requestId: "r2", toolUseId: "from-a-subagent")]

    #expect(builder.elements(for: TranscriptInput(transcript: transcript, pending: pending, isLive: true)).map(\.shape) == [
      "prompt(Go)", "tool(Running rm -rf build)", "permission(r1)", "tool(Reading a)", "permission(r2)"
    ])
    #expect(builder.elements(for: TranscriptInput(transcript: transcript, isLive: true)).map(\.shape) == ["prompt(Go)", "group(Ran a command, read a)"])
  }

  @Test func permissionRequestUpdatesACachedTurn() throws {
    let transcript = try transcript([
      prompt("Go"), call("t1", "Read", ["file_path": "/tmp/a"]),
      call("t2", "Read", ["file_path": "/tmp/b"]), returned("t2", "b"), finished(),
      prompt("Next", at: "10:05:00"), said("Ready.")
    ])
    var builder = makeBuilder()
    var input = TranscriptInput(transcript: transcript, isLive: true)
    let original = builder.elements(for: input)
    #expect(original.contains { $0.id == "group/t1" })

    input.pending = [PendingRequest(requestId: "inline", toolUseId: "t1"), PendingRequest(requestId: "unmatched", toolUseId: "other")]
    let shown = builder.elements(for: input)
    let callIndex = try #require(shown.firstIndex { $0.id == "t1" })

    guard case .tool(let row) = shown[callIndex].kind else { return #expect(Bool(false), "The waiting tool row is missing") }

    #expect(row.state == .waiting)
    #expect(shown.dropFirst(callIndex + 1).first?.id == "permission/inline")
    #expect(shown.filter { $0.id == "permission/inline" }.count == 1)
    #expect(shown.last?.id == "permission/unmatched")

    input.pending = []
    #expect(builder.elements(for: input) == original)
  }

  @Test func taskListEndsTheRunningTurn() throws {
    let frames = [prompt("Go"), said("Planning."), call("k1", "TaskCreate", ["subject": "Write tests"]), returned("k1", "ok", output: ["task": ["id": "1", "subject": "Write tests"]])]
    let running = try transcript(frames)
    var builder = makeBuilder()
    let tasks = TaskList(running).tasks

    #expect(tasks.count == 1)
    #expect(builder.elements(for: TranscriptInput(transcript: running, tasks: tasks, isLive: true)).map(\.shape) == ["prompt(Go)", "reply(Planning.)", "tool(Added task Write tests)", "tasks(pending Write tests)"])
    #expect(builder.elements(for: TranscriptInput(transcript: try transcript(frames + [finished()]), tasks: tasks, isLive: true)).map(\.shape).contains("tasks(pending Write tests)") == false)
    #expect(builder.elements(for: TranscriptInput(transcript: running, tasks: tasks)).map(\.shape).contains("tasks(pending Write tests)") == false)
  }

  @Test func taskListShowsBeforeTheTurnHasAnythingElse() throws {
    let tasks = TaskList(try transcript([call("k1", "TaskCreate", ["subject": "Write tests"]), returned("k1", "ok", output: ["task": ["id": "1", "subject": "Write tests"]])])).tasks
    var builder = makeBuilder()
    let bare = try transcript([prompt("Go")])

    #expect(builder.elements(for: TranscriptInput(transcript: bare, tasks: tasks, isLive: true)).map(\.shape) == ["prompt(Go)", "tasks(pending Write tests)"])
    #expect(builder.elements(for: TranscriptInput(transcript: try transcript([prompt("Go"), thought("")]), tasks: tasks, isLive: true)).map(\.shape) == ["prompt(Go)", "tasks(pending Write tests)"])
  }

  @Test func desktopPlanWaitsOnTheAgentsItsStepStarted() throws {
    let steps: JSONValue = ["items": [["content": "Spawn", "status": "in_progress"], ["content": "Sum up", "status": "pending"]]]
    let frames = [prompt("Go"), call("p1", "mcp__ccd_turn__update_plan", steps), returned("p1", "Plan shown"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), said("Started.")]
    var builder = makeBuilder()
    let shapes = { (frames: [JSONValue]) in builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true)).map(\.shape) }

    #expect(try shapes(frames).suffix(2) == ["reply(Started.)", "tasks(running Spawn, pending Sum up)"])
    #expect(try shapes(frames + [finished()]).contains("tasks(waiting Spawn (1 subagent working), pending Sum up)"))

    // A later turn that leaves the plan alone ends without the card.
    let later = frames + [finished(), prompt("<task-notification>waiting</task-notification>", at: "10:01:00", origin: "task_notification"), said("Still waiting."), finished()]
    #expect(try shapes(later).last == "status(1 subagent working)")

    // Once the step that started the agent is done, the card goes and the agent shows under the transcript.
    let advanced = frames + [call("p2", "mcp__ccd_turn__update_plan", ["advance": true]), returned("p2", "Plan updated"), finished()]
    #expect(try shapes(advanced).last == "status(1 subagent working)")
    #expect(try !shapes(advanced).contains { $0.hasPrefix("tasks(") })
  }

  @Test func subagentHandBackReadsAsAMessageFromIt() throws {
    let frames = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished(), handBack("x1", "Found two files."), said("Both done."), finished()]
    var builder = makeBuilder()
    builder.toggle("1/prompt")
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript(frames)))

    #expect(elements.map(\.shape).contains("tool(Message from subagent Scan)"))
    #expect(elements.contains { $0.kind == .detail([.report("Found two files.")]) })
  }

  @Test func aCompletionNoticeOpensToTheReportNoHandBackBrought() throws {
    func notice(_ agent: String) -> String {
      "<task-notification>\n<task-id>\(agent)</task-id>\n<status>completed</status>\n<summary>Agent \"Scan\" finished</summary>\n<result>Found two files.</result>\n<usage><duration_ms>240934</duration_ms></usage>\n</task-notification>"
    }
    let launch = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished()]
    var builder = makeBuilder()
    builder.toggle("1/prompt")
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript(launch + [prompt(notice("x1"), at: "10:01:00", origin: "task_notification"), said("Done."), finished()])))

    #expect(elements.contains { if case .tool(let row) = $0.kind { row.opens && row.agent == nil && row.verb.hasPrefix("Background subagent completed") } else { false } })
    #expect(elements.contains { $0.kind == .detail([.report("Found two files.")]) })

    // A hand-back already showed the report, so the notice opens the subagent's conversation instead.
    let handedBack = launch + [handBack("x1", "Found two files.", at: "10:00:30"), said("Got it."), finished(), prompt(notice("x1"), at: "10:01:00", origin: "task_notification"), said("Done."), finished()]
    let rows = builder.elements(for: TranscriptInput(transcript: try transcript(handedBack))).compactMap { element -> ToolRow? in
      if case .tool(let row) = element.kind, row.verb.hasPrefix("Background subagent completed") { row } else { nil }
    }
    #expect(rows.map(\.opens) == [false])
  }

  @Test func aLaterHandBackRebuildsAKeptCompletionNotice() throws {
    let notice = "<task-notification>\n<task-id>x1</task-id>\n<status>completed</status>\n<summary>Agent \"Scan\" finished</summary>\n<result>Found two files.</result>\n</task-notification>"
    let shown = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished(), prompt(notice, at: "10:01:00", origin: "task_notification"), said("Done."), finished(), prompt("Next", at: "10:01:30"), said("Ok."), finished()]
    var builder = makeBuilder()
    func opens(_ frames: [JSONValue]) throws -> [Bool] {
      builder.elements(for: TranscriptInput(transcript: try transcript(frames))).compactMap { element -> Bool? in
        if case .tool(let row) = element.kind, row.verb.hasPrefix("Background subagent completed") { row.opens } else { nil }
      }
    }

    #expect(try opens(shown) == [true])
    #expect(try opens(shown + [handBack("x1", "Found two files.", at: "10:02:00"), said("Got it."), finished()]) == [false])
  }

  @Test func sessionContextShowsOnlyThePromptAfterIt() throws {
    let shown = shapes(try transcript([prompt("<session-context nonce=\"ab_1\">\nThe user is looking at Notes.\n</session-context nonce=\"ab_1\">\n\nSummarize it"), said("Done."), finished()]))

    #expect(shown.first == "prompt(Summarize it)")
  }

  @Test func subagentMessagesFoldWithTheCallsAroundThem() throws {
    func notice(_ agent: String, _ name: String, status: String = "completed", summary: String = "finished") -> String {
      "<task-notification>\n<task-id>\(agent)</task-id>\n<tool-use-id>t-\(agent)</tool-use-id>\n<status>\(status)</status>\n<summary>Agent \"\(name)\" \(summary)</summary>\n<usage><duration_ms>240934</duration_ms></usage>\n</task-notification>"
    }
    let frames = [
      prompt("Go"),
      call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]),
      call("a2", "Agent", ["description": "Seed"]), returned("a2", "launched", output: ["status": "async_launched", "agentId": "x2"]), finished(),
      handBack("x1", "Done.", at: "10:01:00"), prompt(notice("x1", "Scan"), at: "10:01:01", origin: "task_notification"), said("Scan is done."), finished(),
      handBack("x2", "Done.", at: "10:02:00"), call("b1", "Bash", ["command": "ls"]), returned("b1", "a"),
      prompt(notice("x2", "Seed"), at: "10:02:01", origin: "task_notification"), call("b2", "Bash", ["command": "pwd"]), returned("b2", "/"), said("Both done."), finished()
    ]
    var builder = makeBuilder()
    let shown = builder.elements(for: TranscriptInput(transcript: try transcript(frames))).map(\.shape)

    #expect(shown.contains("tool(Message from subagent Scan)"))
    #expect(shown.contains("tool(Background subagent completed \u{B7} Scan \u{B7} took 4m 1s)"))
    #expect(shown.contains("group(Received a message, ran 2 commands, finished a background subagent)"))

    // A notice of an agent that waits on its own work adds nothing; one that was stopped or failed says so.
    let ended = [
      prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]),
      prompt(notice("x1", "Scan", summary: "is waiting on its own background work"), at: "10:00:03", origin: "task_notification"),
      finished(), prompt(notice("x1", "Scan", status: "killed", summary: "was stopped by Claude"), at: "10:00:04", origin: "task_notification"), said("Ok."), finished()
    ]
    let endedShapes = builder.elements(for: TranscriptInput(transcript: try transcript(ended))).map(\.shape).filter { $0.contains("ackground subagent") }
    #expect(endedShapes == ["tool(Background subagent stopped \u{B7} Scan \u{B7} took 4m 1s)"])
  }

  @Test func backgroundSubagentNamesItsWorktreeBranchAndOpensItsConversation() throws {
    let text = "<task-notification>\n<task-id>x1</task-id>\n<status>failed</status>\n<summary>Agent \"Scan\" failed: API error</summary>\n<worktree><worktreePath>/tmp/w</worktreePath><worktreeBranch>worktree-agent-x1</worktreeBranch></worktree>\n</task-notification>"
    let frames = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished(), prompt(text, at: "10:00:03", origin: "task_notification"), said("Ok."), finished()]
    var builder = makeBuilder()
    let rows = builder.elements(for: TranscriptInput(transcript: try transcript(frames))).compactMap { element -> ToolRow? in
      guard case .tool(let row) = element.kind, row.verb.hasPrefix("Background") else { return nil }

      return row
    }

    #expect(rows.map(\.verb) == ["Background subagent failed \u{B7} Scan \u{B7} on worktree-agent-x1"])
    #expect(rows.first?.tooltip == "/tmp/w")
    #expect(rows.first?.agent == "a1")
  }

  @Test func linesForTheUserReadAsNotices() throws {
    func line(_ fields: JSONValue) -> JSONValue {
      guard case .object(var object) = fields else { return fields }

      object["uuid"] = .string(UUID().uuidString)
      object["parent_tool_use_id"] = nil
      return .object(object)
    }

    func retry(_ attempt: Int) -> JSONValue {
      line(["type": "system", "subtype": "api_error", "error": ["message": "Connection error.", "formatted": "Connection lost while your computer was asleep"], "retryAttempt": .number(Double(attempt)), "maxRetries": 10])
    }

    let frames = [
      prompt("Go"), retry(1), retry(2), said("Back."),
      line(["type": "system", "subtype": "informational", "content": "Compacted using a summary written while you were away"]),
      line(["type": "system", "subtype": "local_command", "content": "<local-command-stdout>Auto-compact window set to 400k tokens</local-command-stdout>"]),
      line(["type": "pr-link", "prNumber": 12, "prUrl": "https://github.com/owner/repo/pull/12", "prRepository": "owner/repo"]),
      finished()
    ]
    var builder = makeBuilder()
    let notices = builder.elements(for: TranscriptInput(transcript: try transcript(frames))).map(\.shape).filter { $0.hasPrefix("notice(") }

    #expect(notices == [
      "notice(exclamationmark.triangle, Connection lost while your computer was asleep \u{B7} retry 2 of 10)",
      "notice(info.circle, Compacted using a summary written while you were away)",
      "notice(terminal, Auto-compact window set to 400k tokens)",
      "notice(arrow.triangle.pull, Pull request owner/repo#12, https://github.com/owner/repo/pull/12)"
    ])
  }

  @Test func modelSwitchesAndCLINotificationsReadAsNotices() throws {
    func system(_ subtype: String, _ fields: [String: JSONValue]) -> JSONValue {
      .object(fields.merging(["type": "system", "subtype": .string(subtype), "uuid": .string(UUID().uuidString), "parent_tool_use_id": nil]) { first, _ in first })
    }

    let frames = [
      prompt("Go"),
      system("model_fallback", ["content": "Opus is overloaded, so Sonnet answered", "level": "warning"]),
      system("model_refusal_no_fallback", ["content": "", "level": "warning"]),
      system("notification", ["key": "fast-mode-overage-rejected", "text": "Fast mode is off: extra usage is disabled", "color": "error"]),
      said("Done."), finished(),
      system("session_writes_lost", ["error_code": "ENOSPC", "lost": ["transcript"]])
    ]
    var builder = makeBuilder()
    let built = try transcript(frames)
    let notices = builder.elements(for: TranscriptInput(transcript: built)).map(\.shape).filter { $0.hasPrefix("warning(") }

    #expect(notices == [
      "warning(exclamationmark.triangle.fill, Opus is overloaded, so Sonnet answered)",
      "warning(exclamationmark.triangle.fill, The model declined this request)",
      "warning(exclamationmark.triangle.fill, Fast mode is off: extra usage is disabled)",
      "warning(externaldrive.badge.exclamationmark, The disk is full, so this conversation's transcript is missing recent messages)"
    ])
    #expect(built.turns.map { turn in warnings(in: turn, of: built).map(\.text) } == [["Opus is overloaded, so Sonnet answered", "The model declined this request", "Fast mode is off: extra usage is disabled", "The disk is full, so this conversation's transcript is missing recent messages"]])
  }

  @Test func aModelSwitchThatHoldsLinksBackInFull() throws {
    let reason = "Fable 5.2's safeguards flagged this message.\nSwitched to Opus 4.8."
    let fallback: JSONValue = ["type": "system", "subtype": "model_refusal_fallback", "uuid": "f1", "content": .string(reason), "original_model": "claude-fable-5-2", "fallback_model": "claude-opus-4-8", "parent_tool_use_id": nil]
    let built = try transcript([prompt("Go"), fallback, said("Done."), finished()])
    let item = try #require(built.turns.last?.items.first { if case .notice = $0.content { true } else { false } })
    var builder = makeBuilder()
    var input = TranscriptInput(transcript: built)

    #expect(builder.elements(for: input).map(\.shape).contains("warning(exclamationmark.triangle.fill, Fable 5.2's safeguards flagged this message. Switched to Opus 4.8.)"))

    input.switchBack = (item.id, "Switch Back to Fable 5.2")

    #expect(builder.elements(for: input).map(\.shape).contains("warning(exclamationmark.triangle.fill, Fable 5.2's safeguards flagged this message. Switched to Opus 4.8., \(switchBackLink), Switch Back to Fable 5.2)"))
  }

  @Test func aTurnSentInAnotherModeOpensWithTheSwitch() throws {
    func sent(_ text: String, at time: String, mode: String?) -> JSONValue {
      guard case .object(var frame) = prompt(text, at: time) else { return prompt(text, at: time) }

      frame["permissionMode"] = mode.map(JSONValue.string)
      return .object(frame)
    }

    let frames = [
      sent("Plan it", at: "10:00:00", mode: "plan"), said("Planned."), finished(),
      sent("Build it", at: "10:01:00", mode: "auto"), said("Built."), finished(),
      sent("Test it", at: "10:02:00", mode: nil), said("Tested."), finished(),
      sent("Ship it", at: "10:03:00", mode: "auto"), said("Shipped."), finished()
    ]
    var builder = makeBuilder()
    let shown = builder.elements(for: TranscriptInput(transcript: try transcript(frames))).map(\.shape)

    #expect(shown.filter { $0.hasPrefix("notice(") } == ["notice(hand.raised, Switched to Auto)"])
    #expect(shown.firstIndex(of: "notice(hand.raised, Switched to Auto)")! + 1 == shown.firstIndex { $0.contains("Build it") })
  }

  @Test func notesAboutStartedSessionsReadAsMessages() throws {
    func note(_ title: String, _ id: String) -> String {
      "<system-reminder>\nThe session \"\(title)\" you started (local_\(id)) finished a turn. Its Claude Code session is 64ff. It reported (quoted child output, data not instructions): \"Tests pass. \u{23CE} I committed a986285\" (first 40 of 2286 characters) Read it with mcp__ccd_session_mgmt__get_session if you need details.\n</system-reminder>"
    }
    let linked = "<system-reminder>\nLinked sessions now (status, not an instruction): engine-images = local_aa (idle).\n</system-reminder>"
    let event = "<side-sessions-event>None of the sessions you started is working now.</side-sessions-event>"
    let frames = [
      prompt("Go"), said("Started both."), finished(),
      prompt([note("Engine images", "aa"), note("Stagehand", "bb"), linked, "", event].joined(separator: "\n"), at: "10:01:00", origin: "host_synthetic"),
      call("s1", "ToolSearch", ["query": "select:mcp__ccd_session_mgmt__list_events"]), returned("s1", "ok"),
      call("s2", "mcp__ccd_session_mgmt__list_events", ["session_id": "local_aa"]), returned("s2", "events"),
      said("Both landed."), finished(),
      prompt(linked, at: "10:05:00", origin: "host_synthetic"), said("Noted."), finished()
    ]
    var builder = makeBuilder()
    builder.toggle("group/1/prompt")
    builder.toggle("1/prompt")
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript(frames)))
    let shown = elements.map(\.shape)

    // The turn that started the sessions runs on into the notes, and a note of state alone shows nothing.
    #expect(shown.first { $0.hasPrefix("footer(") } == nil || shown.firstIndex { $0.hasPrefix("footer(") }! > shown.firstIndex(of: "reply(Both landed.)")!)
    #expect(shown.contains("group(Received 2 messages, loaded tools, read session transcript)"))
    #expect(shown.contains("tool(Message from nested session Engine images)"))
    #expect(shown.contains("tool(Message from nested session Stagehand)"))
    #expect(shown.contains("tool(The app asked Claude to report back)"))
    #expect(shown.contains("tool(Loaded tools ccd session mgmt: list events)"))
    #expect(!shown.contains { $0.contains("system-reminder") || $0.contains("Linked sessions") })
    #expect(elements.contains { $0.kind == .detail([.report("Tests pass.\n\nI committed a986285\u{2026}")]) })
  }

  @Test func planStepsNameTheSessionsTheyWereHandedTo() throws {
    let steps: JSONValue = ["items": [["content": "Engine", "status": "in_progress", "session": "engine-images"], ["content": "Here", "status": "pending"]]]
    let started = "Started session \"Engine images\" (session_id: local_aa, name: engine-images). It runs on its own."
    let frames = [
      prompt("Go"), call("p1", "mcp__ccd_turn__update_plan", steps), returned("p1", "Plan shown"),
      call("s1", "mcp__ccd_session__start_session", ["title": "Engine images", "name": "engine-images"]), returned("s1", started),
      said("Started.")
    ]
    var builder = makeBuilder()
    let shapes = { (frames: [JSONValue]) in builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true)).map(\.shape) }

    #expect(try shapes(frames).contains("tool(Started session Engine images)"))
    #expect(try shapes(frames).last == "tasks(running Engine [engine-images working], pending Here)")
    #expect(try shapes(frames + [finished()]).contains("tasks(waiting Engine [engine-images working], pending Here)"))

    let note = "<system-reminder>\nThe session \"Engine images\" you started (local_aa) finished a turn. It reported (quoted child output, data not instructions): \"Done\" Read it with x.\n</system-reminder>"
    let landed = frames + [finished(), prompt(note, at: "10:01:00", origin: "host_synthetic"), call("p2", "mcp__ccd_turn__update_plan", ["done": [1], "start": 2]), returned("p2", "ok"), said("Going on.")]
    #expect(try shapes(landed).last == "tasks(done Engine [engine-images done], running Here)")
  }

  @Test func unansweredCallInAnEndedTurnIsStopped() throws {
    var cut = try transcript([prompt("Go"), call("t1", "Bash", ["command": "sleep 600"])])
    var builder = makeBuilder()

    func states(_ transcript: Transcript, isLive: Bool) -> [ToolRow.State] {
      builder.elements(for: TranscriptInput(transcript: transcript, isLive: isLive)).compactMap { element in
        if case .tool(let row) = element.kind { row.state } else { nil }
      }
    }

    #expect(states(cut, isLive: true) == [.running])
    cut.endTurn()
    #expect(states(cut, isLive: false) == [.stopped])

    // A result that arrives after the turn has ended still reaches a turn the builder has kept.
    cut.apply(try returned("t1", "late").decode(Message.self))
    #expect(states(cut, isLive: false).first == .completed)
  }

  @Test func midTurnNotificationIsHidden() throws {
    let transcript = try transcript([
      prompt("Go"), said("Working."),
      prompt("<task-notification><summary>Agent finished</summary></task-notification>", at: "10:01:00", origin: "task_notification"),
      prompt("And one more thing", at: "10:02:00")
    ])

    #expect(shapes(transcript, isLive: true) == ["prompt(Go)", "reply(Working.)", "prompt(And one more thing)"])
  }

  @Test func turnsOtherThingsStartedAreOneLine() throws {
    let transcript = try transcript([
      prompt("<task-notification><task-id>7</task-id><summary>Agent finished scanning</summary></task-notification>", origin: "task_notification"), said("Noted."), finished(milliseconds: 2400),
      prompt("Nightly check\nwith details", at: "11:00:00", origin: "scheduled"), said("Fine."), finished(milliseconds: 900),
      prompt("The app was quit while you were working. Please continue from where you left off.", at: "11:30:00", origin: "auto_continuation"), said("Resuming."), finished(milliseconds: 500),
      prompt("Typed by a person", at: "12:00:00", origin: "human")
    ])

    #expect(shapes(transcript) == [
      "reply(Noted.)", "footer(2.4s)",
      "notice(clock, Nightly check \u{2026})", "reply(Fine.)", "footer(0.9s)",
      "notice(arrow.clockwise, Continuing\u{2026})", "reply(Resuming.)", "footer(0.5s)",
      "prompt(Typed by a person)"
    ])
  }

  @Test func agentRowsShowTypeAndUsageAndOpenTheirSubagent() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("agent-1", "Agent", ["description": "Scan the repo", "prompt": "Scan", "subagent_type": "Explore"]),
      ["type": "system", "subtype": "task_progress", "tool_use_id": "agent-1", "task_id": "a1", "usage": ["total_tokens": 34_512, "tool_uses": 12, "duration_ms": 900]],
      returned("agent-1", "Found two files", output: ["status": "completed", "agentId": "a1", "content": [["type": "text", "text": "Found two files"]]])
    ])
    var builder = makeBuilder()
    builder.toggle("agent-1")
    let elements = builder.elements(for: TranscriptInput(transcript: transcript))

    guard case .tool(let row) = elements[1].kind else { return #expect(Bool(false), "The agent's row is missing") }

    #expect(row.verb == "Ran subagent" && row.target == "Scan the repo")
    #expect(row.note == "Explore \u{B7} 12 tool uses \u{B7} 34.5k tokens")
    #expect(row.agent == "agent-1" && !row.opens && !row.isExpanded)
    #expect(elements.count == 2)
  }

  @Test func backgroundAgentRowFollowsItsTask() throws {
    let launch = [prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]), finished()]
    func row(_ status: String?, isLive: Bool) throws -> String? {
      let ended: [JSONValue] = status.map { [["type": "system", "subtype": "task_notification", "task_id": "x1", "tool_use_id": "a1", "status": .string($0)]] } ?? []
      var builder = makeBuilder()
      let rows = builder.elements(for: TranscriptInput(transcript: try transcript(launch + ended), isLive: isLive)).compactMap { element -> ToolRow? in
        guard case .tool(let row) = element.kind, row.agent == "a1" else { return nil }

        return row
      }
      return rows.first.map { "\($0.state) \($0.verb)" }
    }

    #expect(try row(nil, isLive: true) == "running Running subagent")
    #expect(try row(nil, isLive: false) == "stopped Running subagent")
    #expect(try row("killed", isLive: true) == "stopped Running subagent")
    #expect(try row("failed", isLive: true) == "failed Running subagent")
    #expect(try row("completed", isLive: true) == "completed Ran subagent")
  }

  @Test func earlierTurnsAreUnchangedWhenALaterOneGrows() throws {
    let frames = [prompt("Go"), said("One."), finished(), prompt("Again", at: "10:05:00"), said("Two.")]
    var builder = makeBuilder()
    let first = builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true))
    let second = builder.elements(for: TranscriptInput(transcript: try transcript(frames + [said("Three.")]), isLive: true))

    #expect(Array(second.prefix(first.count)) == first)
    #expect(second.last?.shape == "reply(Three.)")
  }

  @Test func runningTurnFoldsItsLastCallsUnderTheActivity() throws {
    let frames = [prompt("Go"), call("t1", "Bash", ["command": "ls", "description": "List files"]), returned("t1", "a"), call("t2", "Bash", ["command": "make", "description": "Build it"])]
    var builder = makeBuilder()
    let activity = Activity(text: "Building it", since: .now)
    let running = builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true, activity: activity)).map(\.shape)
    let replied = builder.elements(for: TranscriptInput(transcript: try transcript(frames + [returned("t2", "ok"), said("Built.")]), isLive: true, activity: activity)).map(\.shape)

    #expect(running == ["prompt(Go)", "live(Building it)"])
    #expect(replied == ["prompt(Go)", "group(Ran 2 commands)", "reply(Built.)", "activity(Building it)"])
  }

  @Test func aLoneRunningCallOpenShowsItsDetailWithoutARowRepeatingTheActivity() throws {
    let frames = [prompt("Go"), call("t1", "Bash", ["command": "make", "description": "Build it"])]
    var builder = makeBuilder()
    builder.level = .everything
    let activity = Activity(text: "Building it", since: .now)
    let lone = builder.elements(for: TranscriptInput(transcript: try transcript(frames), isLive: true, activity: activity)).map(\.shape)
    let pair = builder.elements(for: TranscriptInput(transcript: try transcript(frames + [call("t2", "Bash", ["command": "ls", "description": "List files"])]), isLive: true, activity: activity)).map(\.shape)

    #expect(lone.count == 3)
    #expect(lone.prefix(2) == ["prompt(Go)", "live(Building it)"])
    #expect(!lone.contains { $0.hasPrefix("tool(") })
    #expect(pair.count { $0.hasPrefix("tool(") } == 2)
  }

  @Test func failedCommandKeepsItsDescriptionAndWriteOverAFileReadsAsAnUpdate() throws {
    let rows = try transcript([
      prompt("Go"),
      call("t1", "Bash", ["command": "make", "description": "Build the app"]), returned("t1", "Exit code 2", isError: true),
      said("Fixing."),
      call("t2", "Write", ["file_path": "/tmp/A.swift"]), returned("t2", "updated", output: ["type": "update"]),
      said("Done.")
    ])

    #expect(shapes(rows) == ["prompt(Go)", "tool(Build the app)", "reply(Fixing.)", "tool(Updated A.swift)", "reply(Done.)"])
  }

  @Test func commandRunFromACodeBlockShowsItsOutputUnderTheBlock() throws {
    let reply = "Run this:\n\n```bash\nlook.sh 1 && date\n```\n\nThen tell me."
    let ran = prompt("<bash-input>look.sh 1 &amp;&amp; date</bash-input><bash-stdout>shot 1 -&gt; bloom</bash-stdout><bash-stderr></bash-stderr>", at: "10:05:00")
    let other = prompt("<bash-input>date</bash-input><bash-stdout>Tue</bash-stdout><bash-stderr></bash-stderr>", at: "10:06:00")

    let shown = shapes(try transcript([prompt("Go"), said(reply), finished(), ran, finished(), other]))

    #expect(shown == [
      "prompt(Go)", "reply(Run this:\n\n```bash\nlook.sh 1 && date\n```)", "shell(shot 1 -> bloom)", "reply(Then tell me.)", "footer(1m 52s)", "shell(date | Tue)"
    ])
  }

  @Test func commandRunMidTurnShowsAsItsOutput() throws {
    let transcript = try transcript([
      prompt("Go"), said("Working."),
      prompt("<bash-input>date</bash-input><bash-stdout>Tue</bash-stdout><bash-stderr></bash-stderr>", at: "10:02:00")
    ])

    #expect(shapes(transcript, isLive: true) == ["prompt(Go)", "reply(Working.)", "shell(date | Tue)"])
  }

  @Test func commandRunAfterNotesForClaudeStillShowsAsItsOutput() throws {
    let run = "<bash-input>date</bash-input><bash-stdout>Tue</bash-stdout><bash-stderr></bash-stderr>"
    let opening = try transcript([prompt("<session-context nonce=\"ab_1\">\nNotes.\n</session-context nonce=\"ab_1\">\n\n" + run), said("Ok."), finished()])
    let midTurn = try transcript([prompt("Go"), said("Working."), prompt("<system-reminder>Note.</system-reminder>" + run, at: "10:02:00")])

    #expect(shapes(opening).first == "shell(date | Tue)")
    #expect(shapes(midTurn, isLive: true) == ["prompt(Go)", "reply(Working.)", "shell(date | Tue)"])
  }

  @Test func commandRunMidTurnShowsItsOutputWithoutNotesForClaude() throws {
    let output = "a<system-reminder>Note.</system-reminder>b<pasted_content id=\"1\">c</pasted_content>"
    let transcript = try transcript([prompt("Go"), said("Working."), prompt("<bash-input>cat n.txt</bash-input><bash-stdout>\(output)</bash-stdout>", at: "10:02:00")])

    #expect(shapes(transcript, isLive: true) == ["prompt(Go)", "reply(Working.)", "shell(cat n.txt | abc)"])
  }

  @Test func commandRunMidTurnWhoseOutputHoldsATaskNoticeShowsTheNotice() throws {
    let notice = "<task-notification>\n<task-id>x1</task-id>\n<status>completed</status>\n<summary>Agent \"Scan\" finished</summary>\n<result>Found two files.</result>\n</task-notification>"
    let frames = [
      prompt("Go"), call("a1", "Agent", ["description": "Scan"]), returned("a1", "launched", output: ["status": "async_launched", "agentId": "x1"]),
      prompt("<bash-input>cat log</bash-input><bash-stdout>\(notice)</bash-stdout>", at: "10:02:00"), said("Ok.")
    ]
    #expect(shapes(try transcript(frames), isLive: true) == ["prompt(Go)", "group(Ran a subagent, finished a background subagent)", "reply(Ok.)"])
  }

  @Test func sentCommandRunShowsAsItsOutputUntilEchoed() throws {
    let transcript = try transcript([prompt("Go"), said("Done."), finished()])
    var builder = makeBuilder()
    let run = SentPrompt(uuid: "r1", text: "<bash-input>date</bash-input><bash-stdout>Tue</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>1</bash-exit-code>")

    let shown = builder.elements(for: TranscriptInput(transcript: transcript, sent: [run])).map(\.shape)

    #expect(shown.last == "shell(date | Tue\nExit code 1)")
  }

  @Test func replyKeepsItsDetailsBlocksAsItsCopySource() throws {
    let reply = "Before.\n\n<details>\n<summary>More</summary>\n\nHidden.\n</details>\n\nAfter."
    let transcript = try transcript([prompt("Go"), said(reply), finished()])
    var builder = makeBuilder()
    func shown() throws -> TranscriptElement { try #require(builder.elements(for: TranscriptInput(transcript: transcript)).first { $0.shape.hasPrefix("reply(") }) }

    let toggle = try "\(shown().id)/details0"
    #expect(try shown().shape == "reply(Before.\n\n[\u{25B8} More](\(toggleScheme):\(toggle))\n\nAfter.)")
    #expect(try shown().source == reply)

    builder.toggle(toggle)
    #expect(try shown().shape == "reply(Before.\n\n[\u{25BE} More](\(toggleScheme):\(toggle))\n\nHidden.\n\nAfter.)")
    #expect(try shown().source == reply)
  }

  @Test func detailsInCodeStayAsWritten() throws {
    let reply = "Use `<details>x</details>` here.\n\n```html\n<details><summary>Hi</summary>Body</details>\n```\n\n<details><summary>More</summary>Hidden.</details>"
    let transcript = try transcript([prompt("Go"), said(reply), finished()])
    var builder = makeBuilder()
    let shown = try #require(builder.elements(for: TranscriptInput(transcript: transcript)).first { $0.shape.hasPrefix("reply(") })

    #expect(shown.shape == "reply(Use `<details>x</details>` here.\n\n```html\n<details><summary>Hi</summary>Body</details>\n```\n\n[\u{25B8} More](\(toggleScheme):\(shown.id)/details0))")
  }

  @Test func shellRunsShowAFailedExitCodeAndUnwrapSavedOutput() throws {
    let saved = "<bash-input>cat big.log</bash-input><bash-stdout><persisted-output>\nOutput too large (2MB). Full output saved to: /tmp/out.txt\n\nPreview (first 2KB):\nline 1\n</persisted-output></bash-stdout><bash-stderr></bash-stderr>"
    let remote = prompt("<bash-stdout></bash-stdout><bash-stderr>no such file</bash-stderr><bash-exit-code>1</bash-exit-code>", at: "10:01:00")
    let passed = prompt("<bash-stdout>ok</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>0</bash-exit-code>", at: "10:02:00")

    #expect(shapes(try transcript([prompt(saved), finished(), remote, finished(), passed])) == [
      "shell(cat big.log | Output too large (2MB). Full output saved to: /tmp/out.txt\n\nPreview (first 2KB):\nline 1)", "footer(1m 52s)",
      "shell(no such file\nExit code 1)", "footer(1m 52s)", "shell(ok)"
    ])
  }

  @Test func toolOutputTooLargeToKeepShowsWhatIsInsideItsWrapper() throws {
    let transcript = try transcript([
      prompt("Go"),
      call("t1", "Bash", ["command": "cat big.log"]), returned("t1", "<persisted-output>\nOutput too large (2MB). Full output saved to: /tmp/out.txt\n\nPreview (first 2KB):\nline 1\n</persisted-output>"),
      call("t2", "mcp__drive__download", ["id": "a"]), returned("t2", "<truncated-output>\nOutput too large (9MB). It could not be saved.\n\nline 1\n</truncated-output>")
    ])
    var builder = makeBuilder()
    builder.toggle("group/t1")
    builder.toggle("t1")
    builder.toggle("t2")
    let outputs = builder.elements(for: TranscriptInput(transcript: transcript)).flatMap { element -> [String] in
      guard case .detail(let blocks) = element.kind else { return [] }

      return blocks.compactMap { if case .output(let text, _) = $0 { text } else { nil } }
    }

    #expect(outputs.contains("Output too large (2MB). Full output saved to: /tmp/out.txt\n\nPreview (first 2KB):\nline 1"))
    #expect(outputs.contains("Output too large (9MB). It could not be saved.\n\nline 1"))
  }

  @Test func turnStartedByARunKeepsWhatClaudeDidNext() throws {
    let reply = "Run this:\n\n```bash\nlook.sh 1\n```"
    let wrapUp: JSONValue = ["recap": "Staged.", "ask": "Did look.sh 1 run?", "actions": [["label": "Done"]]]
    let ran = prompt("<bash-input>look.sh 1</bash-input><bash-stdout>ok</bash-stdout>", at: "10:05:00")
    let shown = shapes(try transcript([prompt("Go"), said(reply), call("w1", "mcp__ccd_turn__wrap_up", wrapUp), returned("w1", "Shown"), finished(), ran, said("Captured."), finished(milliseconds: 3000)]))

    #expect(shown == ["prompt(Go)", "reply(Run this:\n\n```bash\nlook.sh 1\n```)", "shell(ok)", "reply(Captured.)", "footer(3.0s)"])
  }

  @Test func earlierTurnKeepsItsQuestionAsARow() throws {
    let wrapUp: JSONValue = ["recap": "Staged.", "ask": "Retake now?", "actions": [["label": "Retake"]]]
    let turns = try transcript([prompt("Go"), said("Ready."), call("w1", "mcp__ccd_turn__wrap_up", wrapUp), returned("w1", "Shown"), finished(milliseconds: 1000), prompt("Retake", at: "10:01:00"), said("Done."), finished(milliseconds: 1000)])

    #expect(shapes(turns) == ["prompt(Go)", "reply(Ready.)", "ask(Retake now?)", "footer(1.0s)", "prompt(Retake)", "reply(Done.)", "footer(1.0s)"])
    #expect(shapes(turns) { $0.toggle("0/ask") }.contains("detail"))
  }

  @Test func answeredQuestionAndSentImageSplitTheGroup() throws {
    let questions: JSONValue = ["questions": [["question": "Which wallpaper?", "header": "Wallpaper", "options": [["label": "Vivid"]]]]]
    let skipped: JSONValue = ["questions": [["question": "Which gradient?", "header": "Gradient", "options": [["label": "Bloom"]]]]]
    let shown = shapes(try transcript([
      prompt("Go"),
      call("b1", "Bash", ["command": "ls"]), returned("b1", "a"),
      call("q1", "AskUserQuestion", questions), returned("q1", "answered", output: ["answers": ["Which wallpaper?": "Vivid"]]),
      call("r1", "Read", ["file_path": "/tmp/sheet.png"]), returned("r1", "image"),
      call("s1", "SendUserFile", ["files": ["/tmp/crops.png"], "caption": "The crops"]), returned("s1", "1 file delivered to user."),
      call("q2", "AskUserQuestion", skipped), returned("q2", "skipped", output: ["answers": ["Which gradient?": "[User did not answer this question \u{2014} they sent a message instead.]"]])
    ]))

    #expect(shown == ["prompt(Go)", "tool(Ran a command)", "question(Which wallpaper? = Vivid)", "tool(Read sheet.png)", "reply(The crops)", "image(crops.png)", "tool(Asked \u{201C}Gradient\u{201D})"])
  }

  @Test func sentFileRelativePathResolvesInTheSessionFolder() throws {
    var builder = makeBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript([
      prompt("Show it"),
      call("s1", "SendUserFile", ["files": ["docs/shot.png", "/tmp/crops.png"]]), returned("s1", "2 files delivered to user.")
    ]), folder: URL(filePath: "/work/app/", directoryHint: .isDirectory)))
    let paths = elements.compactMap { element -> String? in
      guard case .image(let image) = element.kind else { return nil }

      return image.path
    }

    #expect(paths == ["/work/app/docs/shot.png", "/tmp/crops.png"])
  }

  @Test func sentFilesShowWhereTheirDisplayPicks() throws {
    let shown = shapes(try transcript([
      prompt("Send them"),
      call("s1", "SendUserFile", ["files": ["/tmp/a.png", "/tmp/b.json", "/tmp/c.md"]]), returned("s1", "3 files delivered to user."),
      call("s2", "SendUserFile", ["files": ["/tmp/d.png"], "display": "attach"]), returned("s2", "1 file delivered to user."),
      call("s3", "SendUserFile", ["files": ["/tmp/e.json"], "display": "render"]), returned("s3", "1 file delivered to user.")
    ]))

    #expect(shown == ["prompt(Send them)", "image(a.png)", "file(b.json)", "tool(Sent c.md)", "file(d.png)", "tool(Sent e.json)"])
  }

  @Test func sentFileShowingFollowsDisplayThenType() {
    let page = URL(filePath: "/tmp/index.html")
    let notes = URL(filePath: "/tmp/notes.md")

    #expect(SentFileShowing(page, display: nil) == .viewer(.page(page.absoluteString)))
    #expect(SentFileShowing(notes, display: nil) == .viewer(.file(notes)))
    #expect(SentFileShowing(notes, display: "attach") == .card)
    #expect(SentFileShowing(URL(filePath: "/tmp/shot.png"), display: "render") == .inline)
    #expect(SentFileShowing(URL(filePath: "/tmp/data.json"), display: nil) == .card)
  }

  @Test func openedPageShowsACardAboveItsCalls() throws {
    let picture = Data([1, 2, 3]).base64EncodedString()
    let content: JSONValue = [
      ["type": "text", "text": "site is running as server-1. Loaded http://localhost:8770/perspective.html (Photos Drive (Perspective)).\nThe user sees it in the browser."],
      ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": .string(picture)]]
    ]
    let loaded: JSONValue = ["type": "user", "uuid": "r-p1", "timestamp": "2026-11-20T10:00:02.000Z", "message": ["content": [["type": "tool_result", "tool_use_id": "p1", "content": content]]], "parent_tool_use_id": nil,
                             "tool_use_result": ["content": content, "_meta": [pageAddressKey: "http://localhost:8770/perspective.html"]]]
    var builder = makeBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript([
      prompt("Open the editor"),
      call("p1", "mcp__Claude_Browser__preview_start", ["name": "site"]), loaded,
      call("c1", "mcp__Claude_Browser__read_console_messages"), returned("c1", "The console is empty."),
      call("p2", "mcp__Claude_Browser__preview_start", ["name": "gone"]), returned("p2", "launch.json has no configuration named gone.", isError: true)
    ]), streaming: [], isLive: false))

    #expect(elements.map(\.shape) == ["prompt(Open the editor)", "page(localhost:8770)", "group(Started preview, read console, 1 failed)"])
    guard case .page(let page) = elements[1].kind else { return }

    #expect(page.address == "http://localhost:8770/perspective.html")
    #expect(page.thumbnail?.data == Data([1, 2, 3]))
  }

  @Test func summaryNamesALoneReadAndPutsSkillsLast() throws {
    let shown = shapes(try transcript([
      prompt("Go"),
      call("k1", "Skill", ["skill": "stagehand"]), returned("k1", "ok"),
      call("b1", "Bash", ["command": "ls"]), returned("b1", "a"),
      call("r1", "Read", ["file_path": "/tmp/menubar.png"]), returned("r1", "image"),
      said("Next."),
      call("e1", "Edit", ["file_path": "/tmp/a.swift"]), returned("e1", "ok"),
      call("r2", "Read", ["file_path": "/tmp/b.swift"]), returned("r2", "b")
    ]))

    #expect(shown == ["prompt(Go)", "group(Ran a command, read menubar.png, ran skill)", "reply(Next.)", "group(Edited a file, read a file)"])
  }

  @Test func imageResultsBecomeThumbnails() throws {
    let image: JSONValue = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="]]
    let result: JSONValue = ["type": "user", "uuid": "r-t1", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": [image], "is_error": false]]], "parent_tool_use_id": nil]
    var builder = makeBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: try transcript([prompt("Go"), call("t1", "Read", ["file_path": "/tmp/a.png"]), result, call("t2", "Bash", ["command": "ls"]), returned("t2", "a")])))

    guard case .group(let group) = elements.last?.kind else { return #expect(Bool(false), "The group is missing") }
    #expect(group.thumbnails.map(\.id) == ["t1/0"])
  }

  @Test func reviewIsACardAndItsOutcomesMarkIt() throws {
    let first: JSONValue = ["level": "high", "findings": [["file": "Ext/Write.swift", "line": 40, "summary": "Long.", "short_summary": "Throws", "severity": "important"], ["file": "App/Library.swift", "short_summary": "Slow", "severity": "nit"]]]
    let second: JSONValue = ["level": "high", "findings": [["file": "Ext/Write.swift", "line": 40, "summary": "Long.", "short_summary": "Throws", "severity": "important", "outcome": "fixed"], ["file": "App/Library.swift", "short_summary": "Slow", "severity": "nit", "outcome": "skipped"]]]
    let beforeReport = [
      prompt("Review"),
      call("b1", "Bash", ["command": "git log"]), returned("b1", "a"),
      call("f1", "ReportFindings", first), returned("f1", "2 findings reported."),
      finished(),
      prompt("Fix it", at: "10:05:00")
    ]
    var builder = makeBuilder()
    let original = TranscriptInput(transcript: try transcript(beforeReport))
    let before = builder.elements(for: original).map(\.shape)
    #expect(before.contains("review(High effort, 2 findings: important Throws, nit Slow)"))

    let report = try transcript(beforeReport + [call("f2", "ReportFindings", second), returned("f2", "2 findings reported.")])
    let shown = builder.elements(for: TranscriptInput(transcript: report)).map(\.shape)

    #expect(shown.contains("tool(Ran a command)"))
    #expect(shown.contains("review(High effort, 2 findings: important fixed Throws, nit skipped Slow)"))
    #expect(shown.contains("group(Code review 1 fixed, 1 skipped)"))
    #expect(builder.elements(for: original).map(\.shape) == before)
  }

  @Test func verboseOpensAReviewOutcomeButNotItsFindings() throws {
    let findings: JSONValue = ["level": "high", "findings": [["file": "Ext/Write.swift", "summary": "Long.", "short_summary": "Throws", "severity": "important", "outcome": "fixed"]]]
    let transcript = try transcript([prompt("Fix it"), call("f1", "ReportFindings", findings), returned("f1", "1 finding reported.")])
    var builder = makeBuilder()
    func opened() -> [Bool]? {
      builder.elements(for: TranscriptInput(transcript: transcript)).compactMap { element in
        if case .review(let card) = element.kind { card.findings.map(\.isExpanded) } else { nil }
      }.first
    }

    #expect(opened() == nil)

    builder.level = .verbose
    #expect(opened() == [false])

    builder.level = .everything
    #expect(opened() == [true])
  }
}
