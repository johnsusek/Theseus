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
    #expect(toolPhrase(for: "mcp__Claude_Browser__resize_window").past == "Set viewport")
    #expect(toolSummary([("mcp__theseus__show_file", toolTarget("mcp__theseus__show_file", input: ["path": "docs/README.md"]))]) == "Showed README.md")
  }

  @Test func otherBrowsersReadAsTheViewerBrowsersTools() {
    #expect(toolPhrase(for: "mcp__claude-in-chrome__tabs_create_mcp").past == "Opened tab")
    #expect(toolPhrase(for: "mcp__claude-in-chrome__upload_image").past == "Uploaded image")
    #expect(toolPhrase(for: "mcp__Claude_Preview__preview_start").past == "Started preview")
    #expect(toolPhrase(for: "mcp__Claude_Browser__preview_snapshot").past == "Read page")
    #expect(phraseNames("mcp__claude-in-chrome__computer", input: ["action": "screenshot"]) == ["mcp__claude-in-chrome__computer/screenshot"])
    #expect(phraseNames("mcp__claude-in-chrome__gif_creator", input: ["action": "export"]) == ["mcp__claude-in-chrome__gif_creator/export"])

    let batch: JSONValue = ["actions": [["name": "navigate", "input": ["url": "https://example.com"]], ["name": "computer", "input": ["action": "left_click"]], ["name": "tabs_close_mcp", "input": [:]]]]
    #expect(toolSummary(phraseNames("mcp__claude-in-chrome__browser_batch", input: batch).map { ($0, "") }) == "Opened page, clicked, closed tab")
  }

  @Test func computerUseCallsReadAsTheirActions() {
    #expect(toolPhrase(for: "mcp__computer-use__open_application").past == "Opened app")
    #expect(toolPhrase(for: "mcp__computer-use__screenshot").past == "Captured screen")
    #expect(phraseNames("mcp__computer-use__computer", input: ["action": "dance"]) == ["mcp__computer-use__computer"])

    let batch: JSONValue = ["actions": [["action": "double_click"], ["action": "wait"], ["action": "zoom"]]]
    #expect(toolSummary(phraseNames("mcp__computer-use__computer_batch", input: batch).map { ($0, "") }) == "Clicked, waited, zoomed in")

    let appBatch: JSONValue = ["app": "com.apple.Notes", "actions": [["action": "click"], ["action": "screenshot"]]]
    #expect(toolSummary(phraseNames("mcp__computer-use__app_batch", input: appBatch).map { ($0, "") }) == "Clicked, captured window")
  }

  @Test func paneAndUsageToolsHavePhrases() {
    #expect(toolActivity("mcp__theseus__show_pane", input: ["pane": "bottom_panel"]) == "Opening the bottom panel")
    #expect(toolActivity("mcp__ccd_view__show_pane", input: ["pane": "preview"]) == "Opening the browser")
    #expect(toolActivity("mcp__ccd_view__close_pane", input: ["pane": "tasks"]) == "Closing the tasks pane")
    #expect(toolSummary([("mcp__theseus__get_usage", ""), ("mcp__theseus__close_pane", "")]) == "Checked usage, closed a pane")
  }

  @Test func worktreeMcpAndSessionToolsHavePhrases() {
    #expect(toolActivity("EnterWorktree", input: ["path": "/r/.claude/worktrees/mcp"]) == "Entering worktree mcp")
    #expect(phraseNames("ExitWorktree", input: ["action": "remove"]) == ["ExitWorktree/remove"])
    #expect(toolPhrase(for: phraseNames("ExitWorktree", input: ["action": "keep"])[0]).past == "Left the worktree")
    #expect(toolActivity("ListMcpResourcesTool", input: ["server": "kinocut"]) == "Listing MCP resources of kinocut")
    #expect(toolActivity("ListMcpResourcesTool", input: [:]) == "Listing MCP resources of all servers")
    #expect(toolActivity("mcp__theseus__set_fast_mode", input: ["enabled": false]) == "Turning fast mode off")
    #expect(toolActivity("mcp__theseus__export_transcript", input: ["path": "notes/chat.md"]) == "Exporting transcript chat.md")
    #expect(toolActivity("mcp__theseus__show_artifact", input: ["path": "/r/artifacts/recipe-board"]) == "Showing artifact recipe-board")
    #expect(toolSummary([("mcp__theseus__list_mcp_servers", ""), ("mcp__theseus__set_fast_mode", "on")]) == "Checked MCP servers, turned fast mode on")
  }

  @Test func terminalCommandsReadLikeBash() {
    #expect(toolActivity("mcp__terminal__run_in_terminal", input: ["command": "scripts/restart-runner", "title": "restart runner"]) == "Starting in terminal scripts/restart-runner")
    #expect(toolSummary([("mcp__terminal__run_in_terminal", ""), ("mcp__terminal__read_terminal", "")]) == "Started a command in terminal, read terminal")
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
