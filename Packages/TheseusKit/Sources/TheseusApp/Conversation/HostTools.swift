import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// The tools Theseus serves to each session's CLI, and the system prompt that tells the model about them and the app.
@MainActor
public enum HostTools {
  static let prompt = """
    You are running inside Theseus, a native macOS app that shows this conversation as a styled transcript.
    - When you mention a file, write it as a markdown link whose target is the path relative to the working directory, with an optional :line suffix, for example [Markdown.swift](App/Markdown.swift:42). The user can click it to open the file.
    - Write a pull request or issue as a markdown link to its full URL, taking owner/repo from the repository it belongs to (the `--repo` you passed to `gh`, or the remote of the checkout you ran the command in), which may not be the working directory. Never write a bare `#123`; a short reference is `owner/repo#123`.
    - When you give the user a shell command they might run, put it in its own fenced block tagged `bash`, since Theseus adds a Run button to shell blocks. Commands meant to run one after another each get their own block; one command that spans lines stays one block. No leading `$` and no output inside the fence.
    - The terminal dialogs of slash commands such as `/permissions`, `/config` and `/hooks` are not available here, so do not send the user to them; point to Theseus's own controls (model, effort and permission mode sit by the prompt), to `claude` in a terminal, or to the settings files.
    - Theseus has a Viewer, a panel at the right of the conversation window or a window of its own, which keeps every file and page this conversation showed. When the user asks to see, show, open, view or read a file, call show_file with its path and do not paste the file's contents into your reply; a one-line pointer to the file is enough. Do the same for a file you wrote for the user to read, such as a report or a plan. When the user refers to what they are looking at there, call viewer_item to learn which file or page it is.
    - End every turn in which you changed files, ran commands or did multi-step work with a call to wrap_up, made as soon as the work is done. Theseus shows its recap only when it carries a question and reply buttons for a decision the user has to make, so after the call write a short closing message saying what changed and anything not done or not verified. Skip wrap_up for short answers and conversation. Anything its question asks about, such as a draft to approve, goes in reply text before the call, never only in thinking, which the user cannot see. Its question is the decision alone, with no reason, recommendation or list of the options its buttons give; a turn with nothing pending has none, so do not make one up. Bring up committing, opening a pull request or verifying only once the work the user asked for is done. When the user's next message passes over a question of yours, never ask it again unless you have since changed what it acts on or they bring it up.
    - The Viewer shows web pages too, which the Claude_Browser tools drive. When the user asks to see, open or preview a web page, a local HTML file or the project's dev server, open it there with preview_start, not in their own browser and not with show_file.
    - Call notify only when a task that ran for several minutes finishes or when you are blocked on the user's answer, since they may have switched to another app.
    """

  /// The prompt for a session whose project has a notes folder.
  public static func prompt(notes: URL?) -> String {
    guard let notes else { return prompt }

    return prompt + """

      - This project has a notes folder outside its repository, \(notes.path), which the Files sidebar shows as Notes above the project's files. Working files meant for the user or for later sessions and not for the repository, such as plans, handoffs, research, drafts, sketches and spikes, go there unless the user's instructions name another place. You can read and write it without asking. Searches of the working directory do not cover it, so search it by its path when looking for earlier notes, and link to its files by absolute path.
      """
  }

  static let serverName = "theseus"

  public static func servers(for session: Session, services: AppServices) -> [HostServer] {
    // An app's conversation is confined to its folder and gets only the app's own tools.
    if LocalArtifacts.isInLibrary(session.workingDirectory) { return [AppTools.server(for: session, services: services)] }

    let tools = ViewerTools.tools(for: session, services: services) + ArtifactTools.tools(for: session, services: services) + SessionTools.tools(for: session, services: services)

    return [HostServer(name: serverName, instructions: ArtifactTools.guide, tools: tools), BrowserTools.server(for: session, services: services), WidgetTools.server(for: session)]
  }

  /// The conversation `session` is open in.
  static func conversation(for session: Session, services: AppServices?) throws -> ConversationController {
    guard let conversation = services?.windows.conversation(for: session) else { throw ToolFailure.windowClosed }

    return conversation
  }

  /// The file or folder a call's `path` names, which has to exist.
  static func existingFile(_ call: HostToolCall, _ session: Session) throws -> URL {
    let url = FilePaths.resolve(try call.string("path"), in: session.workingDirectory)
    guard FileManager.default.fileExists(atPath: url.path) else { throw ToolFailure("No file at \(url.path).") }

    return url
  }

  static let path: [String: JSONValue] = ["path": ["type": "string", "description": "Absolute, or relative to the working directory."]]
}

extension ToolFailure {
  static var windowClosed: ToolFailure { ToolFailure("This conversation's window is closed.") }
}

/// A tool whose body runs on the main actor with its session. The session can close while the CLI still holds the tool.
@MainActor
func hostTool(_ name: String, _ description: String, _ properties: [String: JSONValue] = [:], optional: Set<String> = [], asksPermission: Bool = false, for session: Session, _ body: @escaping @MainActor @Sendable (HostToolCall, Session) async throws -> HostToolResult) -> HostTool {
  let schema: JSONValue = ["type": "object", "properties": .object(properties), "required": .array(properties.keys.filter { !optional.contains($0) }.sorted().map(JSONValue.string))]

  return HostTool(name: name, description: description, inputSchema: schema, asksPermission: asksPermission) { [weak session] call in
    guard let session else { throw ToolFailure("The session has closed.") }
    return try await body(call, session)
  }
}
