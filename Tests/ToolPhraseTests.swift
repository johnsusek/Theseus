import Testing
@testable import ClaudeEngine

struct ToolPhraseTests {
  @Test func mcpToolNamesAreReadable() {
    #expect(toolDisplayName("mcp__SafariPilot__get_page_text") == "SafariPilot get page text")
    #expect(toolDisplayName("mcp__1a59c906-04da-521d-bda7-7f71b9f9e01c__batch") == "batch")
    #expect(toolDisplayName("WebFetch") == "WebFetch")
    #expect(toolPhrase(for: "mcp__ccd_sidebar__set_color").past == "Used ccd sidebar set color")
  }

  @Test func artifactAndSessionToolsHavePhrases() {
    #expect(phraseNames("Artifact", input: ["file_path": "/tmp/report.html"]) == ["Artifact/publish"])
    #expect(phraseNames("Artifact", input: ["action": "share"]) == ["Artifact"])
    #expect(toolTarget("Artifact", input: ["file_path": "/tmp/report.html"]) == "report.html")
    #expect(toolSummary([("ArtifactData/read", ""), ("Artifact/list", "")]) == "Read artifact data, listed artifacts")
    #expect(phraseNames("ArtifactData", input: ["action": "batch"]) == ["ArtifactData/write"])
    #expect(phraseNames("ScheduleWakeup", input: ["stop": true]) == ["ScheduleWakeup/stop"])
    #expect(toolActivity("mcp__ccd_session__spawn_task", input: ["title": "Fix stale copy"]) == "Suggesting task Fix stale copy")
    #expect(toolActivity("mcp__theseus__set_model", input: ["model": "opus"]) == "Switching model to opus")
  }

  @Test func tooltipsCutLongTextWithAnEllipsis() {
    let brief = String(repeating: "word ", count: 1000)

    #expect(tooltipText("Short prompt") == "Short prompt")
    #expect(tooltipText(brief).count <= 200)
    #expect(tooltipText(brief).hasSuffix("word\u{2026}"))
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
    #expect(toolTarget("Bash", input: ["command": "swift test --filter X\necho done"]) == "swift test --filter X \u{2026}")
    #expect(toolTarget("Bash", input: ["command": "cd /tmp/a b && cd c && python3 - <<'EOF'"]) == "python3 - <<'EOF'")
    #expect(toolTarget("Bash", input: ["command": "ls"]) == "ls")
    #expect(toolTarget("Grep", input: ["pattern": "TODO"]) == "TODO")
    #expect(toolTarget("WebFetch", input: ["url": "https://example.com/docs/page"]) == "example.com")
    #expect(toolTarget("TaskUpdate", input: ["taskId": "1"]) == "")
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
