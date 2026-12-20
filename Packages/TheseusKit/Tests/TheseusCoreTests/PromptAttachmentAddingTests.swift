import Foundation
import Testing
import TheseusCore

struct PromptAttachmentAddingTests {
  @Test func aFileIsAttachedOnceHoweverItArrives() {
    let file = PromptAttachment(url: URL(filePath: "/tmp/notes.txt"))
    let other = PromptAttachment(url: URL(filePath: "/tmp/other.txt"))
    let paste = PromptAttachment(pastedText: String(repeating: "x", count: 1001))
    let samePaste = PromptAttachment(pastedText: String(repeating: "x", count: 1001))

    let added = PromptAttachment.adding([PromptAttachment(url: URL(filePath: "/tmp/./notes.txt")), other, PromptAttachment(url: URL(filePath: "/tmp/other.txt")), samePaste], to: [file, paste])

    #expect(added.map(\.id) == [file.id, paste.id, other.id, samePaste.id])
  }

  @Test func pastedTextIsSentAheadOfTheTypedText() {
    let paste = PromptAttachment(pastedText: "a long paste")

    #expect(PromptAttachment.blocks(text: "Summarize this", attachments: [paste], base: nil) == [.text("a long paste"), .text("Summarize this")])
  }
}
