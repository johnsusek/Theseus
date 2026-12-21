import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct DraftsTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
  let project = URL(filePath: "/tmp/Pantry")

  @Test func draftsSurviveAFlushAndClear() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let paste = PromptAttachment(pastedText: String(repeating: "x", count: 1001))
    let file = PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))
    let drafts = Drafts(directory: folder)
    drafts.setText("Fix the build", for: .session("a"))
    drafts.setAttachments([paste, file], for: .session("a"))
    drafts.setText("New idea", for: .newConversation(project: project))
    drafts.setAttachments([file], for: .newConversation(project: project))
    drafts.setText("   ", for: .session("b"))
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    await drafts.flush()

    let reloaded = Drafts(directory: folder)
    #expect(reloaded[.session("a")] == Draft(text: "Fix the build", attachments: [paste, file]))
    #expect(reloaded[.newConversation(project: project)] == Draft(text: "New idea", attachments: [file]))
    #expect(reloaded[.session("b")] == Draft())
    #expect(reloaded.sessionIds == ["a"])

    reloaded.setText("", for: .session("a"))
    reloaded.setAttachments([], for: .session("a"))
    await reloaded.flush()
    #expect(Drafts(directory: folder).sessionIds.isEmpty)
  }

  @Test func typingLeavesTheAttachmentsFileAlone() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let attachmentsFile = folder.appending(path: "draft-attachments.plist")
    let drafts = Drafts(directory: folder)
    drafts.setAttachments([PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))], for: .session("a"))
    await drafts.flush()
    #expect(FileManager.default.fileExists(atPath: attachmentsFile.path))

    try FileManager.default.removeItem(at: attachmentsFile)
    drafts.setText("Typed", for: .session("a"))
    drafts.setText("Typed more", for: .session("b"))
    await drafts.flush()
    #expect(!FileManager.default.fileExists(atPath: attachmentsFile.path))
    #expect(Drafts(directory: folder)[.session("b")].text == "Typed more")
  }

  @Test func anUnreadableFileKeepsDraftsForTheLaunchAndIsNotSavedOver() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "draft-text.json")
    let damaged = Data("damaged".utf8)
    try damaged.write(to: file)

    let drafts = Drafts(directory: folder)
    #expect(drafts.files.map { $0.readError != nil } == [true, false])
    drafts.setText("Kept while running", for: .session("a"))
    await drafts.flush()
    #expect(drafts[.session("a")].text == "Kept while running")
    #expect(try Data(contentsOf: file) == damaged)
  }

  @Test func forgettingASessionKeepsTheOthersAndTheNewConversation() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let drafts = Drafts(directory: folder)
    drafts.setText("first", for: .session("a"))
    drafts.setText("second", for: .session("b"))
    drafts.setText("new", for: .newConversation(project: project))
    drafts.forget(["a", "missing"])
    await drafts.flush()

    let reloaded = Drafts(directory: folder)
    #expect(reloaded.sessionIds == ["b"])
    #expect(reloaded[.newConversation(project: project)].text == "new")
  }
}
