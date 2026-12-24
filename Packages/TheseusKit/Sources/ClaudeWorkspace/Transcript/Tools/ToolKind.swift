import ClaudeEngine

/// What a tool call is to the places that treat some tools apart from the rest, made once from the call's name and input.
public enum ToolKind: Sendable, Equatable {
  /// What a file tool does to its file.
  public enum FileAccess: Sendable {
    case read, write, edit
  }

  /// Bash only; the desktop app's terminal command is `terminal`.
  case shell
  /// The desktop app's command in its terminal.
  case terminal
  /// Read, Write, or Edit with MultiEdit and NotebookEdit.
  case file(FileAccess)
  /// Agent, or Task, its earlier name.
  case agent
  /// TaskOutput, which reads a background task's output.
  case taskOutput
  /// SendMessage.
  case message
  /// AskUserQuestion.
  case question
  /// ExitPlanMode, which asks the user to approve a plan.
  case plan
  /// SendUserFile.
  case sentFile
  /// ReportFindings.
  case review
  /// `show_widget` whose input holds its code as a string.
  case widget
  /// The Viewer browser's `preview_start`, which opens a page; the older preview server's is `generic`.
  case page
  /// Theseus's `show_file`.
  case shownFile
  /// Theseus's or the desktop app's `wrap_up`: the turn's recap, question and reply choices.
  case wrapUp
  /// The desktop app's `update_plan`, which sets and advances its task list.
  case planUpdate
  /// The desktop app's `start_session`; Theseus's own is `generic`.
  case startSession
  /// A tool that acts on another session by its id: any of the desktop app's session management tools, and Theseus's archive and unarchive.
  case sessionAction
  /// Theseus's `set_permission_mode`.
  case permissionMode
  /// WebFetch.
  case fetch
  /// Any other tool.
  case generic

  /// The kind of a call to the tool `name` with `input`.
  public init(name: String, input: JSONValue) {
    switch name {
    case ToolName.bash: self = .shell
    case ToolName.terminalRun: self = .terminal
    case ToolName.read: self = .file(.read)
    case ToolName.write: self = .file(.write)
    case ToolName.edit, ToolName.multiEdit, ToolName.notebookEdit: self = .file(.edit)
    case ToolName.agent, ToolName.task: self = .agent
    case ToolName.taskOutput: self = .taskOutput
    case ToolName.sendMessage: self = .message
    case ToolName.askUserQuestion: self = .question
    case ToolName.exitPlanMode: self = .plan
    case ToolName.sendUserFile: self = .sentFile
    case ToolName.reportFindings: self = .review
    case ToolName.showWidget where input["widget_code"]?.string != nil: self = .widget
    case ToolName.previewStart: self = .page
    case ToolName.showFile: self = .shownFile
    case ToolName.wrapUp, ToolName.desktopWrapUp: self = .wrapUp
    case ToolName.updatePlan: self = .planUpdate
    case ToolName.startSession: self = .startSession
    case ToolName.archiveSession, ToolName.unarchiveSession: self = .sessionAction
    case _ where name.hasPrefix(ToolName.sessionManagementPrefix): self = .sessionAction
    case ToolName.setPermissionMode: self = .permissionMode
    case ToolName.webFetch: self = .fetch
    default: self = .generic
    }
  }
}
