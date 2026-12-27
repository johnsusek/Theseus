/// The names of the tools Theseus treats apart from the rest, as the CLI, Theseus's own servers and the desktop app's write them.
public enum ToolName {
  public static let bash = "Bash"
  public static let read = "Read"
  public static let write = "Write"
  public static let edit = "Edit"
  public static let multiEdit = "MultiEdit"
  public static let notebookEdit = "NotebookEdit"
  /// The tools whose input names the file they read or change.
  public static let files: Set = [read, write, edit, multiEdit, notebookEdit]
  /// The txt MCP server's one tool, which reads and edits any number of files in a call.
  public static let txt = "mcp__txt__tool"
  public static let agent = "Agent"
  /// The Agent tool's earlier name.
  public static let task = "Task"
  public static let taskOutput = "TaskOutput"
  public static let sendMessage = "SendMessage"
  public static let askUserQuestion = "AskUserQuestion"
  public static let exitPlanMode = "ExitPlanMode"
  public static let sendUserFile = "SendUserFile"
  public static let reportFindings = "ReportFindings"
  public static let webFetch = "WebFetch"
  public static let scheduleWakeup = "ScheduleWakeup"
  public static let cronCreate = "CronCreate"
  public static let cronDelete = "CronDelete"

  public static let wrapUp = "mcp__theseus__wrap_up"
  public static let showFile = "mcp__theseus__show_file"
  public static let setPermissionMode = "mcp__theseus__set_permission_mode"
  public static let archiveSession = "mcp__theseus__archive_session"
  public static let unarchiveSession = "mcp__theseus__unarchive_session"
  public static let previewStart = "mcp__Claude_Browser__preview_start"

  public static let terminalRun = "mcp__terminal__run_in_terminal"
  public static let desktopWrapUp = "mcp__ccd_turn__wrap_up"
  public static let updatePlan = "mcp__ccd_turn__update_plan"
  public static let startSession = "mcp__ccd_session__start_session"
  public static let showWidget = "mcp__visualize__show_widget"
  /// The desktop app's tools that act on a session by its id.
  public static let sessionManagementPrefix = "mcp__ccd_session_mgmt__"
}
