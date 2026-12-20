import Testing
@testable import TheseusCore

@Suite struct AttachmentRunQueueTests {
  private func photos(_ range: Range<Int>) -> [String] { range.map { "attachments/IMG_\($0).heic" } }

  @Test func twentyFivePhotosMakeARunOfTwentyThenOneOfFive() {
    var queue = AttachmentRunQueue()

    queue.add(photos(0..<25), for: ["inventory.md"])

    #expect(queue.start(approved: ["inventory.md"]) == AttachmentRunQueue.Run(trigger: "inventory.md", attachments: photos(0..<20)))
    #expect(queue.start(approved: ["inventory.md"]) == nil)

    queue.finish()

    #expect(queue.start(approved: ["inventory.md"]) == AttachmentRunQueue.Run(trigger: "inventory.md", attachments: photos(20..<25)))

    queue.finish()

    #expect(queue.start(approved: ["inventory.md"]) == nil)
    #expect(queue.isIdle)
  }

  @Test func importsDuringARunWaitForTheNext() {
    var queue = AttachmentRunQueue()

    queue.add(photos(0..<3), for: ["inventory.md"])
    _ = queue.start(approved: ["inventory.md"])
    queue.add(photos(3..<5) + photos(3..<4), for: ["inventory.md"])

    #expect(queue.start(approved: ["inventory.md"]) == nil)

    queue.finish()

    #expect(queue.start(approved: ["inventory.md"])?.attachments == photos(3..<5))
  }

  @Test func aTriggerNoLongerApprovedLosesItsWait() {
    var queue = AttachmentRunQueue()

    queue.add(photos(0..<3), for: ["a.md", "b.md"])

    #expect(queue.start(approved: ["b.md"])?.trigger == "b.md")

    queue.finish()

    #expect(queue.start(approved: ["a.md", "b.md"]) == nil)
  }

  @Test func triggersTakeTurns() {
    var queue = AttachmentRunQueue()

    queue.add(photos(0..<25), for: ["a.md", "b.md"])

    let order = (0..<4).compactMap { _ in
      defer { queue.finish() }
      return queue.start(approved: ["a.md", "b.md"]).map { "\($0.trigger) \($0.attachments.count)" }
    }

    #expect(order == ["a.md 20", "b.md 20", "a.md 5", "b.md 5"])
  }

  @Test func thePromptNamesEachAttachmentAndAnImagesPreview() {
    let prompt = AttachmentRunQueue.prompt("Add each item.", attachments: [("attachments/IMG_1.heic", ".previews/IMG_1.heic.jpg"), ("attachments/list.pdf", nil)])

    #expect(prompt == "Add each item.\n\nNew attachments:\n- attachments/IMG_1.heic (preview: .previews/IMG_1.heic.jpg)\n- attachments/list.pdf")
  }
}
