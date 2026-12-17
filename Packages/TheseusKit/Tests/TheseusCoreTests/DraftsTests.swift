import Foundation
import Testing
@testable import TheseusCore

struct DraftsTests {
  @Test func attachmentsSurviveAndClear() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
    Drafts.attachmentsFile = folder.appending(path: "Draft Attachments.plist")

    let paste = PromptAttachment(pastedText: String(repeating: "x", count: 1001))
    let file = PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))
    Drafts.setAttachments([paste, file], for: "a")
    Drafts.setAttachments([file], for: "b")

    #expect(Drafts.attachments(for: "a") == [paste, file])
    #expect(Drafts.attachments(for: "b") == [file])

    Drafts.setAttachments([], for: "a")
    #expect(Drafts.attachments(for: "a").isEmpty)
    #expect(Drafts.attachments(for: "b") == [file])
  }
}
