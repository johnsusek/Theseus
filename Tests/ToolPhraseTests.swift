import Testing
@testable import ClaudeEngine

struct ToolPhraseTests {
  @Test func mcpToolNamesAreReadable() {
    #expect(toolDisplayName("mcp__SafariPilot__get_page_text") == "SafariPilot get page text")
    #expect(toolDisplayName("mcp__1a59c906-04da-521d-bda7-7f71b9f9e01c__batch") == "batch")
    #expect(toolDisplayName("WebFetch") == "WebFetch")
    #expect(toolPhrase(for: "mcp__ccd_sidebar__set_pinned").past == "Used ccd sidebar set pinned")
  }

  @Test func backgroundBrowserChapterAndWidgetToolsHavePhrases() {
    #expect(toolActivity("Monitor", input: ["description": "Requests to the dev server"]) == "Starting monitor Requests to the dev server")
    #expect(toolSummary([("TaskOutput", ""), ("TaskStop", ""), ("TaskStop", "")]) == "Read task output, stopped 2 tasks")
    #expect(toolActivity("mcp__ccd_session__mark_chapter", input: ["title": "Rounding helper"]) == "Starting chapter Rounding helper")
    #expect(toolTarget("mcp__visualize__show_widget", input: ["title": "cli_to_scaler_flow"]) == "cli to scaler flow")
    #expect(toolPhrase(for: "mcp__visualize__read_me").past == "Read widget guide")
    #expect(toolSummary([("EnterPlanMode", ""), ("ExitPlanMode", "")]) == "Entered plan mode, proposed a plan")
    #expect(toolPhrase(for: "mcp__Claude_Browser__resize_window").past == "Resized window")
    #expect(toolSummary([("mcp__theseus__show_file", toolTarget("mcp__theseus__show_file", input: ["path": "docs/README.md"]))]) == "Showed README.md")
  }

  @Test func targetsAreFileNamesCommandsAndPatterns() {
    #expect(toolTarget("Read", input: ["file_path": "/tmp/Sources/TerminalView.swift"]) == "TerminalView.swift")
    #expect(toolTarget("NotebookEdit", input: ["notebook_path": "/tmp/a.ipynb"]) == "a.ipynb")
    #expect(toolTarget("Bash", input: ["command": "swift test --filter X\necho done"]) == "swift\u{2026}")
    #expect(toolTarget("Bash", input: ["command": "cd /tmp/a b && cd c && python3 - <<'EOF'"]) == "python3\u{2026}")
    #expect(toolTarget("Bash", input: ["command": "ls"]) == "ls")
    #expect(toolTarget("Grep", input: ["pattern": "TODO"]) == "TODO")
    #expect(toolTarget("WebFetch", input: ["url": "https://example.com/docs/page"]) == "example.com")
    #expect(toolTarget("TaskUpdate", input: ["taskId": "1"]) == "")
  }

  @Test func descriptionsTakeTheRowsTense() {
    #expect(conjugated("List project folder contents", isRunning: false) == "Listed project folder contents")
    #expect(conjugated("List project folder contents", isRunning: true) == "Listing project folder contents")
    #expect(conjugated("Quit keeping windows, relaunch, list restored windows", isRunning: false) == "Quit keeping windows, relaunch, list restored windows")
    #expect(conjugated("Quit the app", isRunning: true) == "Quitting the app")
    #expect(["Open the transcript", "Strengthen the instruction and build"].map { conjugated($0, isRunning: false) } == ["Open the transcript", "Strengthen the instruction and build"])
    #expect(["Run the tests", "Stop the server", "Create a file", "Copy notes", "Commit it", "Show status"].map { conjugated($0, isRunning: false) } == ["Ran the tests", "Stopped the server", "Created a file", "Copied notes", "Committed it", "Showed status"])
    #expect(["Run the tests", "Stop the server", "Create a file", "Tie it", "Open it"].map { conjugated($0, isRunning: true) } == ["Running the tests", "Stopping the server", "Creating a file", "Tying it", "Opening it"])
    #expect(conjugated("Checking status", isRunning: false) == "Checking status")
    #expect(conjugated("Generate the wallpapers and preview bloom's crop", isRunning: true) == "Generating the wallpapers and previewing bloom's crop")
    #expect(conjugated("Capture shot 1 and render it", isRunning: false) == "Captured shot 1 and rendered it")
    #expect(conjugated("Build and test", isRunning: false) == "Built and tested")
    #expect(conjugated("Compare light and dark mode", isRunning: false) == "Compared light and dark mode")
    #expect(conjugated("List files and folders", isRunning: false) == "Listed files and folders")
    #expect(conjugated("Show branch and folder", isRunning: false) == "Showed branch and folder")
    #expect(conjugated("Say yes", isRunning: false) == "Said yes")
    #expect(conjugated("Pay the invoice", isRunning: true) == "Paying the invoice")
    #expect(conjugated("git: status", isRunning: false) == "git: status")
    #expect(toolActivity("Bash", input: ["command": "ls", "description": "List files"]) == "Listing files")
  }

  @Test func longCommandsLoseTheirMiddle() {
    let command = String(repeating: "a", count: 60) + String(repeating: "b", count: 60)
    let cut = oneLine(command, limit: 80)

    #expect(cut.count == 80)
    #expect(cut.hasPrefix("aaa") && cut.hasSuffix("bbb") && cut.contains("\u{2026}"))
  }

  @Test func summaryCountsEachKindOfCall() {
    #expect(toolSummary([("Read", "/a.swift"), ("Read", "/b.swift"), ("Bash", "swift test")]) == "Read 2 files, ran a command")
    #expect(toolSummary([("Edit", "/a.swift"), ("Grep", "TODO"), ("Glob", "*.swift"), ("MultiEdit", "/b.swift"), ("Edit", "/a.swift")]) == "Edited 2 files, ran 2 searches")
    #expect(toolSummary([("Write", "/notes.md"), ("mcp__SafariPilot__click", "")]) == "Created notes.md, used SafariPilot click")
    #expect(toolSummary([("Write", "/axd/main.swift"), ("Bash", ""), ("Read", "/shots/00s.png")]) == "Created a file, ran a command, read a file")
    #expect(toolSummary([("WebFetch", "example.com")]) == "Fetched example.com")
    #expect(toolSummary([("Bash", ""), ("Read", "/tmp/x/out.txt"), ("Skill", "code-review")]) == "Ran a command, read out.txt, ran skill")
  }
}
