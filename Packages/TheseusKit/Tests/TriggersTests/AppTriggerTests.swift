import Foundation
import Testing
import Triggers

@Suite struct AppTriggerTests {
  private let library = URL(filePath: "/Users/someone/Library/Application Support/Theseus/Apps", directoryHint: .isDirectory)
  private let inLibrary = "/Users/someone/Library/Application Support/Theseus/Apps/home/app/.claude/triggers/receipts.md"
  private let outside = "/Users/someone/Code/App/.claude/triggers/receipts.md"

  @Test func attachmentsInTheLibraryParses() throws {
    let file = try TriggerFile.parse("---\nname: Receipts\non: attachments\nmodel: haiku\n---\nFile each receipt.", path: inLibrary, library: library)

    #expect(file.event == .attachments)
    #expect(file.name == "Receipts")
    #expect(file.model == "haiku")
    #expect(file.prompt == "File each receipt.")
    #expect(file.project.path.hasSuffix("/Apps/home/app"))
  }

  @Test func attachmentsOutsideTheLibraryIsAProblem() {
    #expect(throws: TriggerFile.Problem.attachmentsOutsideApp) { try TriggerFile.parse("---\non: attachments\n---\nGo.", path: outside, library: library) }
  }

  @Test(arguments: [("gate", "scripts/check.sh"), ("allow", "Read, Edit"), ("permission-mode", "acceptEdits"), ("path", "inbox")])
  func restrictedKeysAreProblemsInTheLibrary(key: String, value: String) {
    for event in ["attachments", "manual", "schedule\nevery: day\nat: 09:00"] {
      #expect(throws: TriggerFile.Problem.appKey(key)) { try TriggerFile.parse("---\non: \(event)\n\(key): \(value)\n---\nGo.", path: inLibrary, library: library) }
    }
  }

  @Test func theSameKeysAreFineOutsideTheLibrary() throws {
    let file = try TriggerFile.parse("---\non: file\npath: inbox\ngate: scripts/check.sh\nallow: Read\npermission-mode: acceptEdits\n---\nGo.", path: outside, library: library)

    #expect(file.gate == "scripts/check.sh")
    #expect(file.allow == ["Read"])
    #expect(file.permissionMode == "acceptEdits")
  }

  @Test func emptyRestrictedKeysAreAllowedInTheLibrary() throws {
    let file = try TriggerFile.parse("---\non: attachments\nallow:\ngate:\n---\nGo.", path: inLibrary, library: library)

    #expect(file.allow.isEmpty)
    #expect(file.gate == nil || file.gate == "")
    #expect(file.permissionMode == "dontAsk")
  }

  @Test func otherEventsStillParseInTheLibrary() throws {
    let file = try TriggerFile.parse("---\non: manual\n---\nGo.", path: inLibrary, library: library)

    #expect(file.event == .manual)
  }

  @Test func theLibraryPrefixMatchesWholeFolders() {
    #expect(TriggerFile.isAppTrigger(inLibrary, library: library))
    #expect(!TriggerFile.isAppTrigger(outside, library: library))
    #expect(!TriggerFile.isAppTrigger(library.path + "-other/home/app/.claude/triggers/a.md", library: library))
    #expect(!TriggerFile.isAppTrigger(library.path + "/../Code/a.md", library: library))
  }

  /// The trigger AppGuide.md shows Claude is one Theseus runs.
  @Test func theGuidesExampleIsAnAttachmentsTrigger() throws {
    let guide = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/TheseusApp/Apps/AppGuide.md").standardizedFileURL
    let text = try String(contentsOf: guide, encoding: .utf8)
    let start = try #require(text.range(of: "```markdown\n"))
    let end = try #require(text.range(of: "\n```", range: start.upperBound..<text.endIndex))
    let file = try TriggerFile.parse(String(text[start.upperBound..<end.lowerBound]), path: inLibrary, library: library)

    #expect(file.event == .attachments)
    #expect(file.name == "Catalog new photos")
    #expect(file.model == "sonnet")
    #expect(file.effort == "medium")
    #expect(file.prompt.hasPrefix("Each new attachment"))
  }

  @Test func problemsHaveMessages() {
    #expect(TriggerFile.Problem.appKey("gate").errorDescription?.contains("gate") == true)
    #expect(TriggerFile.Problem.attachmentsOutsideApp.errorDescription?.isEmpty == false)
  }
}
