import Foundation
import Testing
@testable import TheseusCore

struct HandoffTests {
  private func titles(_ markdown: String) -> [String] { Handoff.tasks(in: markdown).map(\.text) }

  @Test func readsNextAndBrokenFlaky() {
    let markdown = """
      # Handoff

      Intro text with a list:

      - not a task

      ## Next

      - Wire the panel
      - Add the strings

      ## Broken / flaky

      - The swipe test fails on CI
      """
    #expect(titles(markdown) == ["Wire the panel", "Add the strings", "The swipe test fails on CI"])
  }

  @Test func skipsDoneButReadsNextAndBroken() {
    let markdown = """
      ## Done

      - Parser

      ## Next

      - Screen

      ## Broken

      - Layout jumps
      """
    #expect(titles(markdown) == ["Screen", "Layout jumps"])
  }

  @Test func readsNotExercisedAndOpenButNotVerified() {
    let markdown = """
      ## Verified live (runs 1 to 5)

      - Sending works

      ## Not exercised yet

      - Dragging a file

      ## Open

      - Which symbol to use
      """
    #expect(titles(markdown) == ["Dragging a file", "Which symbol to use"])
  }

  @Test func readsOpenNotDecidedButNotDecisions() {
    let markdown = """
      ## Decisions so far

      - Stock controls only

      ## Open (not decided)

      - Where the date goes
      """
    #expect(titles(markdown) == ["Where the date goes"])
  }

  @Test func aParagraphWithoutListsHasNoTasks() {
    #expect(Handoff.tasks(in: "# Theme work\n\nThe dark palette is half done; carry on from the token list.").isEmpty)
  }

  @Test func headingWordsMatchWhole() {
    #expect(titles("## Nextcloud sync\n\n- one\n\n## Leftovers\n\n- two\n\n## Follow-up\n\n- three\n\n## TODO\n\n- four") == ["three", "four"])
  }

  @Test func skipsCheckedBoxesAndStripsUnchecked() {
    #expect(titles("## Next\n\n- [x] Done thing\n- [X] Also done\n- [ ] Open thing") == ["Open thing"])
  }

  @Test func nestedItemsAndLaterParagraphsMakeNoTasks() {
    let markdown = """
      ## Next

      - Build the screen, with its panels
        sized by constraints
        - a nested detail
        - another

        A second paragraph of the item.
      - Second task
      """
    #expect(titles(markdown) == ["Build the screen, with its panels sized by constraints", "Second task"])
  }

  @Test func readsNumberedLists() {
    #expect(titles("## Next\n\n1. First\n2. Second\n10) Tenth") == ["First", "Second", "Tenth"])
  }

  @Test func ignoresHeadingsAndItemsInsideFences() {
    let markdown = """
      ## Next

      - Real task

      ```
      ## Done
      - fenced item
      ```

      - Another real task

      ~~~
      - also fenced
      ~~~
      """
    #expect(titles(markdown) == ["Real task", "Another real task"])
  }

  @Test func titlesLoseMarksAndTextKeepsThem() throws {
    let task = try #require(Handoff.tasks(in: "## Next\n\n- Fix `send_now` in **ConversationView** and _the_ [docs](https://example.com/a_b) for snake_case").first)
    #expect(task.text == "Fix `send_now` in **ConversationView** and _the_ [docs](https://example.com/a_b) for snake_case")
    #expect(task.title == "Fix send_now in ConversationView and the docs for snake_case")
  }

  @Test func titlesKeepMarksInsideCodeSpans() throws {
    let task = try #require(Handoff.tasks(in: "## Next\n\n- Move **`notes/*.md`** and `_private` files").first)
    #expect(task.title == "Move notes/*.md and _private files")
  }

  @Test func fencesInsideItemsAtFourSpaces() {
    let markdown = """
      ## Next

      - Run the suite:
          ```
          ## Done
          - fenced item
          ```
      - Second task
      """
    #expect(titles(markdown) == ["Run the suite:", "Second task"])
  }

  @Test func thematicBreaksEndItems() {
    #expect(titles("## Next\n\n- First\n---\n- - -\n- Second\n***") == ["First", "Second"])
  }

  @Test func emptyItemsAndBoxesMakeNoTasks() {
    #expect(titles("## Next\n\n- [ ]\n-\n- [ ]  Spaced box\n-\n  Text on the next line") == ["Spaced box", "Text on the next line"])
  }

  @Test func parsesEveryTaskPastTheShownLimit() {
    let markdown = "## Next\n\n" + (1...7).map { "- Task \($0)" }.joined(separator: "\n")
    #expect(Handoff.tasks(in: markdown).count == 7)
    #expect(Handoff.shownTasks == 5)
  }

  // MARK: Finding

  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "HandoffTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  @Test func findsAnyLetterCaseInRootOrder() async throws {
    let project = try folder()
    let added = try folder()
    try write("## Next\n\n- Project task", to: project.appending(path: "handoff.md"))
    try write("## Next\n\n- Added task", to: added.appending(path: "HandOff.MD"))

    let found = await Handoff.find(in: [project, added])

    #expect(found.map(\.file.lastPathComponent) == ["handoff.md", "HandOff.MD"])
    #expect(found.map { $0.tasks.map(\.text) } == [["Project task"], ["Added task"]])
    #expect(found.allSatisfy { $0.modified != nil })
  }

  @Test func skipsMissingRootsWhitespaceFilesAndDeeperFiles() async throws {
    let project = try folder()
    let blank = try folder()
    let missing = project.appending(path: "gone")
    try write("## Next\n\n- Too deep", to: project.appending(path: "notes/HANDOFF.md"))
    try write("  \n\n\t\n", to: blank.appending(path: "HANDOFF.md"))

    #expect(await Handoff.find(in: [missing, project, blank]).isEmpty)
  }

  @Test func aFileWithNoTasksStillCounts() async throws {
    let project = try folder()
    try write("# Theme work\n\nCarry on.", to: project.appending(path: "HANDOFF.md"))

    let found = await Handoff.find(in: [project])

    #expect(found.count == 1)
    #expect(found.first?.tasks.isEmpty == true)
  }
}
