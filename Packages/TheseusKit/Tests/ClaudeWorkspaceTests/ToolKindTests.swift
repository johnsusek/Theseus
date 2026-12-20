import ClaudeEngine
import ClaudeWorkspace
import Testing

struct ToolKindTests {
  @Test func namesWithTheSameTreatmentShareAKind() {
    #expect(ToolKind(name: "Task", input: [:]) == .agent)
    #expect(ToolKind(name: "Agent", input: [:]) == .agent)
    #expect(ToolKind(name: "mcp__ccd_turn__wrap_up", input: [:]) == .wrapUp)
    #expect(ToolKind(name: "mcp__theseus__wrap_up", input: [:]) == .wrapUp)
  }

  @Test func bashIsApartFromTheTerminalTool() {
    #expect(ToolKind(name: "Bash", input: [:]) == .shell)
    #expect(ToolKind(name: "mcp__terminal__run_in_terminal", input: [:]) == .terminal)
  }

  @Test func fileToolsSayHowTheyUseTheFile() {
    #expect(ToolKind(name: "Read", input: [:]) == .file(.read))
    #expect(ToolKind(name: "Write", input: [:]) == .file(.write))
    #expect(ToolKind(name: "Edit", input: [:]) == .file(.edit))
    #expect(ToolKind(name: "MultiEdit", input: [:]) == .file(.edit))
    #expect(ToolKind(name: "NotebookEdit", input: [:]) == .file(.edit))
  }

  @Test func sessionToolsActOnASessionById() {
    #expect(ToolKind(name: "mcp__ccd_session_mgmt__get_session", input: [:]) == .sessionAction)
    #expect(ToolKind(name: "mcp__theseus__archive_session", input: [:]) == .sessionAction)
    #expect(ToolKind(name: "mcp__theseus__unarchive_session", input: [:]) == .sessionAction)
    #expect(ToolKind(name: "mcp__theseus__list_sessions", input: [:]) == .generic)
    #expect(ToolKind(name: "mcp__ccd_session__start_session", input: [:]) == .startSession)
    #expect(ToolKind(name: "mcp__theseus__start_session", input: [:]) == .generic)
  }

  @Test func aWidgetNeedsItsCodeAsAString() {
    #expect(ToolKind(name: "mcp__visualize__show_widget", input: ["widget_code": "<svg/>"]) == .widget)
    #expect(ToolKind(name: "mcp__visualize__show_widget", input: [:]) == .generic)
    #expect(ToolKind(name: "mcp__visualize__show_widget", input: ["widget_code": 3]) == .generic)
  }

  @Test func onlyTheViewerBrowsersPreviewIsAPage() {
    #expect(ToolKind(name: "mcp__Claude_Browser__preview_start", input: [:]) == .page)
    #expect(ToolKind(name: "mcp__Claude_Preview__preview_start", input: [:]) == .generic)
    #expect(ToolKind(name: "mcp__Claude_Browser__navigate", input: [:]) == .generic)
  }
}
