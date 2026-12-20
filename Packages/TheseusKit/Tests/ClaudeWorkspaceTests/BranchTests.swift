import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

/// Transcript lines linked the way the CLI links them, for a conversation whose second prompt was sent again.
private enum Lines {
  static func id(_ number: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", number) }

  static let (p1, a1, p2, a2, p3, a3, p4) = (id(1), id(2), id(3), id(4), id(5), id(6), id(7))

  static func prompt(_ id: String, after parent: String?, _ text: String, cwd: String? = nil) -> JSONValue {
    ["type": "user", "uuid": .string(id), "parentUuid": parent.map(JSONValue.string) ?? .null, "cwd": cwd.map(JSONValue.string) ?? .null, "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": .string(text)]]
  }

  static func reply(_ id: String, after parent: String, _ text: String) -> JSONValue {
    ["type": "assistant", "uuid": .string(id), "parentUuid": .string(parent), "message": ["id": .string(id), "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": .string(text)]]]]
  }

  static func first(cwd: String? = nil) -> [JSONValue] { [prompt(p1, after: nil, "First", cwd: cwd), reply(a1, after: p1, "One"), prompt(p2, after: a1, "Second"), reply(a2, after: p2, "Two")] }

  static let again = [prompt(p3, after: a1, "Third"), reply(a3, after: p3, "Three")]

  static func text(_ lines: [JSONValue]) throws -> String { try lines.map { String(decoding: try $0.encoded(), as: UTF8.self) + "\n" }.joined() }
}

struct BranchTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: "claude-branches-\(UUID().uuidString)")
  var file: URL { directory.appending(path: "session.jsonl") }

  func write(_ lines: [JSONValue]) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Lines.text(lines).write(to: file, atomically: true, encoding: .utf8)
  }

  func append(_ text: String) throws {
    let handle = try FileHandle(forWritingTo: file)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
  }

  func read(_ reader: inout TranscriptHistoryReader, branch: String? = nil) throws -> [String]? {
    try reader.read(file, branch: branch, leavesLastTurnOpen: false, keepsAgentsActive: false)?.messages.compactMap(\.uuid)
  }

  @Test func showsTheNewestVersionOfAPromptSentAgain() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    try write(Lines.first() + Lines.again)

    let newest = try Transcript(contentsOf: file)
    #expect(newest.messages.compactMap(\.uuid) == [Lines.p1, Lines.a1, Lines.p3, Lines.a3])
    #expect(newest.turns.compactMap(\.prompt?.text) == ["First", "Third"])
    #expect(newest.versions(of: 0) == nil)
    #expect(newest.versions(of: 1)?.ids == [Lines.p2, Lines.p3])
    #expect(newest.versions(of: 1)?.index == 1)
    #expect(newest.earlierVersionTurn == nil)

    var reader = TranscriptHistoryReader()
    let earlier = try #require(try reader.read(file, branch: Lines.p2, leavesLastTurnOpen: false, keepsAgentsActive: false))
    #expect(earlier.messages.compactMap(\.uuid) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])
    #expect(earlier.versions(of: 1)?.index == 0)
    #expect(earlier.earlierVersionTurn == 1)

    #expect(try TranscriptHistoryReader.read(file, through: Lines.a2).messages.compactMap(\.uuid) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])
    #expect(try TranscriptHistoryReader.read(file, through: Lines.a3).messages.compactMap(\.uuid) == [Lines.p1, Lines.a1, Lines.p3, Lines.a3])
  }

  @Test func followsAPromptSentAgainWhileItReads() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    try write(Lines.first())

    var reader = TranscriptHistoryReader()
    var pinned = TranscriptHistoryReader()
    #expect(try read(&reader) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])
    #expect(try read(&pinned, branch: Lines.p2) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])

    try append(Lines.text(Lines.again))
    #expect(try read(&reader) == [Lines.p1, Lines.a1, Lines.p3, Lines.a3])
    #expect(try read(&pinned, branch: Lines.p2) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])

    // A prompt sent on the earlier version makes its branch the newest.
    try append(Lines.text([Lines.prompt(Lines.p4, after: Lines.a2, "Fourth")]))
    #expect(try read(&reader) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2, Lines.p4])
    #expect(try read(&pinned, branch: Lines.p2) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2, Lines.p4])
  }

  @Test func keepsWhatFollowsTheTurnBeforeAReplacedPrompt() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    let (reminder, duration) = (Lines.id(20), Lines.id(21))

    // The first version follows the lines the CLI wrote after the turn before it; the second follows that turn's last message.
    try write([
      Lines.prompt(Lines.p1, after: nil, "First"),
      Lines.reply(Lines.a1, after: Lines.p1, "One"),
      ["type": "attachment", "uuid": .string(reminder), "parentUuid": .string(Lines.a1), "attachment": ["type": "task_reminder"]],
      ["type": "system", "subtype": "turn_duration", "uuid": .string(duration), "parentUuid": .string(reminder), "durationMs": 1500],
      Lines.prompt(Lines.p2, after: duration, "Second"),
      Lines.reply(Lines.a2, after: Lines.p2, "Two")
    ] + Lines.again)

    let transcript = try Transcript(contentsOf: file)
    #expect(transcript.turns.compactMap(\.prompt?.text) == ["First", "Third"])
    #expect(transcript.turns.first?.duration == .milliseconds(1500))
    #expect(transcript.versions(of: 1)?.ids == [Lines.p2, Lines.p3])
  }

  @Test func promptSentAgainWaitsForItsWholeLine() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    try write(Lines.first())
    try append(String(try Lines.text([Lines.again[0]]).dropLast()))

    var reader = TranscriptHistoryReader()
    #expect(try read(&reader) == [Lines.p1, Lines.a1, Lines.p2, Lines.a2])

    try append("\n")
    #expect(try read(&reader) == [Lines.p1, Lines.a1, Lines.p3])
  }

  @Test func promptSentAgainLiveJoinsItsVersions() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: directory) } }
    try write(Lines.first() + Lines.again)

    var transcript = try TranscriptHistoryReader.read(file, through: Lines.a1)
    #expect(transcript.turns.count == 1)

    transcript.replacedPrompts = [Lines.p2, Lines.p3]
    let echo: JSONValue = ["type": "user", "uuid": .string(Lines.p4), "isReplay": true, "parent_tool_use_id": .null, "session_id": "session", "message": ["role": "user", "content": "Fourth"]]
    transcript.apply(try Message.decode(echo, from: try echo.encoded()))
    #expect(transcript.turns.last?.promptId == Lines.p4)
    #expect(transcript.versions(of: 1)?.ids == [Lines.p2, Lines.p3, Lines.p4])
    #expect(transcript.versions(of: 1)?.index == 2)

    let cut = try Transcript(contentsOf: file).ending(beforeTurn: 1)
    #expect(cut.messages.compactMap(\.uuid) == [Lines.p1, Lines.a1])
    #expect(cut.turns.count == 1)
  }
}

@MainActor
struct BranchWorkspaceTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "claude-branch-workspace-\(UUID().uuidString)")
  var repo: URL { root.appending(path: "repo") }

  func makeWorkspace() throws -> Workspace {
    let script = try #require(Bundle.module.url(forResource: "fake_claude", withExtension: "py", subdirectory: "Fixtures"))
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"))
    workspace.modelServers = ModelServerStore(listURL: root.appending(path: "model-servers.json"), cacheDirectory: root.appending(path: "Model Lists"))
    return workspace
  }

  func writeTranscript(_ lines: [JSONValue]) throws {
    let directory = root.appending(path: "projects/-repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Lines.text(lines).write(to: directory.appending(path: "a.jsonl"), atomically: true, encoding: .utf8)
  }

  /// Sends `flags`, which the fake CLI answers with what it was launched with.
  func launchFlags(_ live: LiveSession, _ session: Session) async throws -> String {
    try await live.send("flags")

    for _ in 0..<200 where session.transcript.turns.last?.result == nil { try await Task.sleep(for: .milliseconds(25)) }

    return try #require(session.transcript.turns.last?.result?.result)
  }

  @Test func promptSentAgainResumesTheSameSessionAtTheMessageBeforeIt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript(Lines.first(cwd: repo.path))

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let first = try await workspace.open(session)
    let live = try await workspace.rewind(session, to: Lines.a1, replacing: Lines.p2)

    #expect(!first.isRunning)
    #expect(live !== first)
    #expect(session.live === live)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First"])

    let flags = try await launchFlags(live, session)
    #expect(flags.contains("--resume a"))
    #expect(flags.contains("--resume-session-at \(Lines.a1)"))
    #expect(!flags.contains("--fork-session"))

    await live.close()
  }

  @Test func earlierVersionShowsAcrossLaunchesUntilTheConversationOpens() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript(Lines.first(cwd: repo.path) + Lines.again)

    var workspace = try makeWorkspace()
    try await workspace.reload()
    var session = try #require(workspace.session("a"))
    try await workspace.loadHistory(session)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First", "Third"])

    // The newest version needs nothing kept to show it.
    try await workspace.showBranch(session, holding: Lines.p3)
    #expect(session.branch == nil)

    try await workspace.showBranch(session, holding: Lines.p2)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First", "Second"])
    #expect(session.transcript.earlierVersionTurn == 1)

    workspace = try makeWorkspace()
    try await workspace.reload()
    session = try #require(workspace.session("a"))
    #expect(session.branch == Lines.p2)
    try await workspace.loadHistory(session)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First", "Second"])

    // The CLI resumes on the newest branch, so the conversation turns back to it.
    let live = try await workspace.open(session)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First", "Third"])
    #expect(session.branch == nil)

    let flags = try await launchFlags(live, session)
    #expect(!flags.contains("--resume-session-at"))
    await live.close()

    workspace = try makeWorkspace()
    try await workspace.reload()
    #expect(workspace.session("a")?.branch == nil)
  }

  @Test func promptOfAnEarlierVersionIsSentAgainOnTheNewestBranch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript(Lines.first(cwd: repo.path) + Lines.again)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    try await workspace.showBranch(session, holding: Lines.p2)

    let live = try await workspace.rewind(session, to: Lines.a1, replacing: Lines.p2)
    #expect(session.branch == nil)
    #expect(session.transcript.turns.compactMap(\.prompt?.text) == ["First"])
    #expect(try await launchFlags(live, session).contains("--resume-session-at \(Lines.a1)"))
    await live.close()
  }
}
