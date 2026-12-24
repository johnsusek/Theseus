import Foundation
import Testing
import Triggers

@Suite struct AppletTriggerTests {
  private let library = URL(filePath: "/Users/someone/Library/Application Support/Theseus/Applets", directoryHint: .isDirectory)
  private let inLibrary = "/Users/someone/Library/Application Support/Theseus/Applets/home/applet/.claude/triggers/receipts.md"
  private let outside = "/Users/someone/Code/Applet/.claude/triggers/receipts.md"

  @Test func attachmentsInTheLibraryParses() throws {
    let file = try TriggerFile.parse("---\nname: Receipts\non: attachments\nmodel: haiku\n---\nFile each receipt.", path: inLibrary, library: library)

    #expect(file.event == .attachments)
    #expect(file.name == "Receipts")
    #expect(file.model == "haiku")
    #expect(file.prompt == "File each receipt.")
    #expect(file.project.path.hasSuffix("/Applets/home/applet"))
  }

  @Test func attachmentsOutsideTheLibraryIsAProblem() {
    #expect(throws: TriggerFile.Problem.attachmentsOutsideApplet) { try TriggerFile.parse("---\non: attachments\n---\nGo.", path: outside, library: library) }
  }

  @Test(arguments: [("gate", "scripts/check.sh"), ("allow", "Read, Edit"), ("permission-mode", "acceptEdits"), ("path", "inbox")])
  func restrictedKeysAreProblemsInTheLibrary(key: String, value: String) {
    for event in ["attachments", "manual", "schedule\nevery: day\nat: 09:00"] {
      #expect(throws: TriggerFile.Problem.appletKey(key)) { try TriggerFile.parse("---\non: \(event)\n\(key): \(value)\n---\nGo.", path: inLibrary, library: library) }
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
    #expect(TriggerFile.isAppletTrigger(inLibrary, library: library))
    #expect(!TriggerFile.isAppletTrigger(outside, library: library))
    #expect(!TriggerFile.isAppletTrigger(library.path + "-other/home/applet/.claude/triggers/a.md", library: library))
    #expect(!TriggerFile.isAppletTrigger(library.path + "/../Code/a.md", library: library))
  }

  /// The trigger AppletGuide.md shows Claude is one the agent runs.
  @Test func theGuidesExampleIsAnAttachmentsTrigger() throws {
    let guide = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/AppletConversations/Resources/AppletGuide.md").standardizedFileURL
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
    #expect(TriggerFile.Problem.appletKey("gate").errorDescription?.contains("gate") == true)
    #expect(TriggerFile.Problem.attachmentsOutsideApplet.errorDescription?.isEmpty == false)
  }
}
