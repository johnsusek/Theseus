import Testing
import TheseusCore

struct MemoryIndexRemovalTests {
  @Test(arguments: ["\n", "\r\n"])
  func undoKeepsInterveningChanges(_ newline: String) {
    let original = ["# Memory", "- [Draft](draft.md) - working notes", "- [Other](other.md)", ""].joined(separator: newline)
    let deletion = MemoryIndexRemoval(removing: "draft.md", from: original)
    #expect(deletion.text == ["# Memory", "- [Other](other.md)", ""].joined(separator: newline))
    let added = "- [New](new.md)" + newline
    #expect(deletion.restoring(in: deletion.text + added) == original + added)
  }

  @Test func removesOnlyTheTargetLinkFromSharedProse() {
    let original = "Read [Draft](draft.md) and [Other](other.md).\r\n"
    let deletion = MemoryIndexRemoval(removing: "draft.md", from: original)
    #expect(deletion.text == "Read Draft and [Other](other.md).\r\n")
    #expect(deletion.restoring(in: deletion.text) == original)

    let changed = "See [Other](other.md) first.\r\n"
    #expect(deletion.restoring(in: changed) == changed + "- [Draft](draft.md)")
  }
}
