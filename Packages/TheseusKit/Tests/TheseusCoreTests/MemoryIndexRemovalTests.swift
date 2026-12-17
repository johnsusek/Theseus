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

  @Test func restoresIdenticalLinksUnderTheirOwnHeadingsAfterRedo() {
    let link = "- [Draft](draft.md)\n"
    let original = "# Work\n" + link + "# Home\n" + link
    let unrelated = "# Personal\n- [Other](other.md)\n"
    let removal = MemoryIndexRemoval(removing: "draft.md", from: original)
    let restored = removal.restoring(in: unrelated + removal.text)
    #expect(restored == unrelated + original)

    let redone = MemoryIndexRemoval(removing: "draft.md", from: restored)
    #expect(redone.text == unrelated + removal.text)
    #expect(redone.restoring(in: redone.text) == restored)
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
