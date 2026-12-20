import AppKit
import ClaudeEngine
import ClaudeWorkspace
import IOKit.pwr_mgt
import TheseusCore
@_spi(Host) import TheseusExtensionKit
import UniformTypeIdentifiers
import UserNotifications

/// The tools Theseus serves to each session's CLI, and the system prompt that tells the model about them and the app.
@MainActor
enum HostTools {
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
  static func prompt(notes: URL?) -> String {
    guard let notes else { return prompt }

    return prompt + """

      - This project has a notes folder outside its repository, \(notes.path), which the Files sidebar shows as Notes above the project's files. Working files meant for the user or for later sessions and not for the repository, such as plans, handoffs, research, drafts, sketches and spikes, go there unless the user's instructions name another place. You can read and write it without asking. Searches of the working directory do not cover it, so search it by its path when looking for earlier notes, and link to its files by absolute path.
      """
  }

  static let serverName = "theseus"

  static func servers(for session: Session, app: AppDelegate) -> [HostServer] {
    // An app's conversation is confined to its folder and gets only the app's own tools.
    if LocalArtifacts.isInLibrary(session.workingDirectory) { return [AppTools.server(for: session, app: app)] }

    func tool(_ name: String, _ description: String, _ properties: [String: JSONValue] = [:], optional: Set<String> = [], asksPermission: Bool = false, _ body: @escaping @MainActor @Sendable (HostToolCall, Session) async throws -> HostToolResult) -> HostTool {
      hostTool(name, description, properties, optional: optional, asksPermission: asksPermission, for: session, body)
    }

    func existingFile(_ call: HostToolCall, _ session: Session) throws -> URL {
      let url = FilePaths.resolve(try call.string("path"), in: session.workingDirectory)
      guard FileManager.default.fileExists(atPath: url.path) else { throw ToolFailure("No file at \(url.path).") }
      return url
    }

    func live(_ session: Session) throws -> LiveSession {
      guard let live = session.live, live.isRunning else { throw ToolFailure("The session is not running.") }
      return live
    }

    /// A custom-model session's model, effort and fast mode are fixed by its server launch.
    func claudeLive(_ session: Session) throws -> LiveSession {
      if let custom = session.customModel { throw ToolFailure("This session runs on \(custom.modelId), whose model, effort and fast mode can't change.") }

      return try live(session)
    }

    func setPane(_ call: HostToolCall, _ session: Session, shown: Bool, app: AppDelegate?) throws -> HostToolResult {
      guard let conversation = app?.conversation(for: session) else { throw ToolFailure("This conversation's window is closed.") }
      guard let pane = ProjectWindowController.Pane(rawValue: try call.string("pane")) else { throw ToolFailure("No pane named \(try call.string("pane")).") }

      conversation.host.setPane(pane, shown: shown, for: conversation)
      let open = ProjectWindowController.Pane.allCases.filter { conversation.host.isShown($0, for: conversation) }.map(\.rawValue)
      return "Open panes: \(open.isEmpty ? "none" : open.joined(separator: ", "))."
    }

    func targetSession(_ call: HostToolCall, _ session: Session, app: AppDelegate?) throws -> Session {
      let id = try call.string("session_id")

      if id == "self" { return session }

      guard let target = app?.workspace.session(id), target.agent == nil else { throw ToolFailure("No conversation has the id \(id); list_sessions gives the ids.") }
      return target
    }

    /// The app folder a call names, or the native artifact the Viewer shows.
    func appFolder(_ call: HostToolCall, _ session: Session, _ conversation: ConversationController) throws -> URL {
      if let path = call.arguments["app"]?.string { return FilePaths.resolve(path, in: session.workingDirectory) }

      guard let shown = conversation.viewer.shownExtension else { throw ToolFailure("The Viewer shows no native artifact; name its folder in app.") }

      return shown.loaded.folder
    }

    let path: [String: JSONValue] = ["path": ["type": "string", "description": "Absolute, or relative to the working directory."]]
    let pane: [String: JSONValue] = ["pane": ["type": "string", "enum": .array(ProjectWindowController.Pane.allCases.map { .string($0.rawValue) })]]

    let tools = [
      tool("show_file", "Shows a file to the user in Theseus's Viewer; call it whenever the user wants to see a file, instead of quoting the file in your reply.", path) { [weak app] call, session in
        let url = try existingFile(call, session)
        guard let conversation = app?.conversation(for: session) else { throw ToolFailure("This conversation's window is closed.") }

        conversation.showInViewer(.file(url))
        return "Shown \(url.path) in the Viewer."
      },
      tool("show_artifact", "Shows a folder as an artifact, giving it an artifact.json naming it, either as a web page from its index.html or, with Swift files and no index.html, as a native SwiftUI artifact built and run in a sandbox and opened at its first Viewer tab or else its first sidebar list, and replies with its tabs and lists or the compiler's errors; a native artifact the user has not approved and let Claude control opens on its approval page instead.", path) { [weak app] call, session in
        let folder = try existingFile(call, session)
        guard let app, let conversation = app.conversation(for: session) else { throw ToolFailure("This conversation's window is closed.") }

        let loader = app.extensionLoader

        if AppBundle.isApp(folder) {
          // As with any artifact, nothing of an app the user has not vouched for reaches the reply.
          guard loader.isVouched(folder) else { throw ToolFailure("App \(LocalArtifact.id(for: folder)) is opened by the user.") }
          guard let (loaded, errors) = try await app.appHost.show(folder) else { return HostToolResult("Opened the app at \(folder.path). It has no Swift files yet, so it shows no window.") }
          guard loader.isVouched(loaded.folder) else { throw ToolFailure("App \(loaded.id) is opened by the user.") }

          let contents = loaded.contents
          let windows = contents?.windows ?? []
          let lines = windows.isEmpty
            ? contents?.tabs.first.map { ["- one window showing its first ViewerTab \"\($0.title.isEmpty ? loaded.name : $0.title)\""] } ?? []
            : windows.map { "- AppWindow \"\($0.title.isEmpty ? loaded.name : $0.title)\"\($0.id.isEmpty ? "" : " with id \"\($0.id)\"")" }
          let failed = errors.isEmpty ? "" : "The newest build failed, and the build before it still runs:\n\(LoadedExtension.text(errors))\n\n"

          return HostToolResult("\(failed)Opened the app \(loaded.name) from \(loaded.folder.path) in its own process.\n" + (lines.isEmpty ? "It declares no window." : "It declares:\n" + lines.joined(separator: "\n")))
        }

        let artifact = try app.localArtifacts.open(folder)

        guard artifact.isNative else {
          guard try AppSource.read(appFolder: artifact.folder) == nil else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

          conversation.showInViewer(.page(artifact.url.absoluteString))
          return HostToolResult("Showing \(artifact.manifest.name) from \(artifact.folder.path) at \(artifact.url.absoluteString) in the Viewer.")
        }

        app.shownArtifacts.record(artifact.folder, session: session.id)

        // Nothing of a folder the user has not vouched for reaches the reply: no name, titles or compiler output.
        if loader.approval(of: artifact.folder) == .unapproved {
          conversation.viewer.show(MountAddress(artifact: artifact.id), title: artifact.manifest.name)
          return "App \(artifact.id) waits for the user on its approval page."
        }

        guard loader.isVouched(artifact.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }

        let (loaded, errors) = try await conversation.showNative(artifact.folder)
        guard loader.isVouched(loaded.folder) else { throw ToolFailure("App \(artifact.id) is opened by the user.") }
        guard let contents = loaded.contents else { throw ToolFailure("The artifact did not load.") }

        let tabLines = contents.tabs.map { tab in
          let address = loader.address(of: loaded.folder, mount: tab.id).url
          let page = ViewerItems.pageId(address).flatMap(conversation.viewer.extensionPages.page(for:))

          return "- ViewerTab \"\(tab.title.isEmpty ? loaded.name : tab.title)\" at \(address.absoluteString)\(page.map { ", open as tab \($0.id)" } ?? "")"
        }
        let listLines = contents.lists.map { list in
          let page = conversation.host.split.container?.extensionLists.page(for: loader.address(of: loaded.folder, list: list.id))

          return "- SidebarList \"\(list.title)\"\(page.map { ", open as tab \($0.id)" } ?? ", not shown yet")"
        }
        let lines = tabLines + listLines
        let failed = errors.isEmpty ? "" : "The newest build failed, and the user sees these errors in place of the view, with the build before it still running under them:\n\(LoadedExtension.text(errors))\n\n"

        return HostToolResult("\(failed)Showing \(loaded.name) from \(loaded.folder.path).\n" + (lines.isEmpty ? "It declares no tab or list." : "It declares:\n" + lines.joined(separator: "\n")))
      },
      tool("send_to_app", "Turns files and text into a native artifact's data files, in its data folder, through a separate Claude turn and reports the changes.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "files": ["type": "array", "items": ["type": "string"], "description": "Text files to send, absolute or relative to the working directory, at most 1 MB each."], "text": ["type": "string", "description": "Text to send, such as part of the conversation."], "instruction": ["type": "string", "description": "What to do with what is sent, such as \"add these recipes\"."]], optional: ["app", "files", "text"], asksPermission: true) { [weak app] call, session in
        guard let app, let conversation = app.conversation(for: session) else { throw ToolFailure("This conversation's window is closed.") }

        let instruction = try call.string("instruction")
        let files = (call.arguments["files"]?.array ?? []).compactMap(\.string).map { FilePaths.resolve($0, in: session.workingDirectory) }

        let folder = try appFolder(call, session, conversation)
        let loader = app.extensionLoader

        do {
          return HostToolResult(try await loader.send(files: files, text: call.arguments["text"]?.string ?? "", instruction: instruction, to: folder, in: conversation.host))
        } catch where !loader.isVouched(folder) {
          log.error("Send to app failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not send data to app \(LocalArtifact.id(for: folder)).")
        }
      },
      tool("edit_app", "Changes a native artifact's code as the instruction says, through a separate Claude run that can read and write only the app's folder, and replies once the app has rebuilt.", ["app": ["type": "string", "description": "The app's folder, absolute or relative to the working directory; the native artifact selected in the Viewer when left out."], "instruction": ["type": "string", "description": "The change to make, such as \"add a toolbar with a search field\"."]], optional: ["app"], asksPermission: true) { [weak app] call, session in
        guard let app, let conversation = app.conversation(for: session) else { throw ToolFailure("This conversation's window is closed.") }

        let folder = try appFolder(call, session, conversation)
        let instruction = try call.string("instruction")
        let loader = app.extensionLoader

        do {
          return HostToolResult(try await loader.edit(folder, instruction: instruction, in: conversation.host))
        } catch where !loader.isVouched(folder) {
          log.error("Editing app failed: \(error.localizedDescription, privacy: .private)")
          throw ToolFailure("Could not edit app \(LocalArtifact.id(for: folder)).")
        }
      },
      tool("viewer_item", "Says which file or page the Viewer has selected and whether the Viewer is on screen.") { [weak app] _, session in
        guard let viewer = app?.conversation(for: session)?.viewer else { throw ToolFailure("This conversation's window is closed.") }

        let state = viewer.isVisible ? "on screen" : "hidden"
        guard let item = viewer.selected else { return "The Viewer is \(state) and has nothing selected." }

        if item.kind == .file { return "The Viewer is \(state), showing the file \(item.address)." }

        if let mount = MountAddress(item.address), let loader = app?.extensionLoader,
           let folder = loader.folder(for: mount), !loader.isVouched(folder) {
          return HostToolResult("The Viewer is \(state), showing app \(mount.artifact).")
        }

        let address = viewer.shownPage?.url?.absoluteString ?? item.address
        return "The Viewer is \(state), showing the page \(item.title.isEmpty ? address : "\(item.title) at \(address)")."
      },
      tool("reveal_in_finder", "Selects a file or folder in a Finder window.", path) { call, session in
        let url = try existingFile(call, session)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return "Revealed \(url.path) in Finder."
      },
      tool("open_file", "Opens a document or folder in its default app; it refuses apps and scripts, which you run with Bash instead.", path) { call, session in
        let url = try existingFile(call, session)
        var type: UTType?

        do {
          type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        } catch {
          log.error("Could not read the type of \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        let isProgram = [UTType.application, .executable, .script].contains { type?.conforms(to: $0) == true }

        if isProgram || (!url.hasDirectoryPath && FileManager.default.isExecutableFile(atPath: url.path)) {
          throw ToolFailure("open_file does not open apps or scripts. Run them with Bash so the user can approve the command.")
        }

        guard NSWorkspace.shared.open(url) else { throw ToolFailure("No app opened \(url.path).") }
        return "Opened \(url.path)."
      },
      tool("notify", "Posts a macOS notification that brings the user back to this conversation when clicked.", ["title": ["type": "string"], "body": ["type": "string"]]) { call, session in
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw ToolFailure("Notifications are turned off for Theseus in System Settings.") }

        let content = UNMutableNotificationContent()
        content.title = try call.string("title")
        content.body = try call.string("body")
        content.sound = .default
        content.userInfo = ["session": session.id]
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        return "Notification posted."
      },
      tool("set_model", "Switches this session's model from the next request on.", ["model": ["type": "string", "description": "A model id or alias, such as opus or sonnet."]]) { call, session in
        let live = try claudeLive(session)
        let name = try call.string("model")
        let models = live.initializeInfo?.models ?? []
        guard let model = models.first(where: { [$0.value, $0.displayName].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) else {
          throw ToolFailure("Unknown model \(name). Choose one of: \(models.map(\.value).joined(separator: ", ")).")
        }

        try await live.setModel(model.value)
        return "Model set to \(model.displayName)."
      },
      tool("set_effort", "Changes this session's reasoning effort.", ["level": ["type": "string", "description": "low, medium, high, xhigh or max, as the model supports."]]) { call, session in
        let live = try claudeLive(session)
        let level = try call.string("level")
        let levels = live.modelInfo?.supportedEffortLevels ?? []
        guard levels.contains(level) else { throw ToolFailure("This model does not take effort \(level). Choose one of: \(levels.joined(separator: ", ")).") }

        try await live.setEffort(level)
        return "Effort set to \(effortName(level))."
      },
      tool("set_fast_mode", "Turns this session's fast mode on or off.", ["enabled": ["type": "boolean"]]) { call, session in
        let live = try claudeLive(session)
        guard let enabled = call.arguments["enabled"]?.bool else { throw ToolFailure("enabled must be true or false.") }
        guard !enabled || live.modelInfo?.supportsFastMode == true else { throw ToolFailure("This model does not support fast mode.") }

        try await live.setFastMode(enabled)
        return "Fast mode \(enabled ? "on" : "off")."
      },
      tool("set_permission_mode", "Asks the user to switch this session's permission mode.", ["mode": ["type": "string", "enum": ["default", "acceptEdits", "plan", "auto"]], "reason": ["type": "string", "description": "One sentence the user reads before approving."]], optional: ["reason"], asksPermission: true) { call, session in
        guard call.wasAllowed else { throw ToolFailure("Changing permission mode needs the user's approval in Theseus.") }

        let live = try live(session)
        let mode = PermissionMode(rawValue: try call.string("mode"))
        guard [.default, .acceptEdits, .plan, .auto].contains(mode) else { throw ToolFailure("Choose default, acceptEdits, plan or auto.") }
        guard mode != .auto || (session.customModel == nil && live.modelInfo?.supportsAutoMode == true) else { throw ToolFailure("This model does not support auto mode.") }

        try await live.setPermissionMode(mode)
        return "Permission mode set to \(modeName(mode))."
      },
      tool("wrap_up", "Puts a recap of this turn's work under the turn, with one question and reply buttons when the user has a decision to make.", ["recap": ["type": "string", "description": "Two or three sentences to the user: what is now true or changed, and what is not done or not verified."], "ask": ["type": "string", "description": "One short question the user must answer, if any, about text already written in this turn's replies."], "actions": ["type": "array", "items": ["type": "string"], "maxItems": 2, "description": "With ask: one to three word answers the user can click, your recommendation first."]], optional: ["ask", "actions"]) { _, _ in
        "Recorded. End the turn with a short closing message saying what changed."
      },
      tool("set_title", "Renames this conversation in Theseus's window title and session lists.", ["title": ["type": "string"]]) { [weak app] call, session in
        let title = try call.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let app else { throw ToolFailure("Theseus is quitting.") }

        try app.workspace.rename(session, to: title.isEmpty ? nil : title)
        return title.isEmpty ? "Title cleared." : "Title set to \(title)."
      },
      tool("start_session", "Starts a conversation nested under this one in the sidebar and sends it a prompt; it sees nothing of this conversation, so the prompt must be a complete brief.", ["prompt": ["type": "string"], "title": ["type": "string", "description": "Its name in session lists."], "model": ["type": "string", "description": "A model id or alias, such as opus or sonnet; this session's model when left out."], "effort": ["type": "string", "description": "low, medium, high, xhigh or max; this session's effort when left out."]], optional: ["title", "model", "effort"]) { [weak app] call, session in
        let caller = try live(session)
        let prompt = try call.string("prompt")
        guard let app else { throw ToolFailure("Theseus is quitting.") }

        let custom = session.customModel
        let settings: SessionSettings
        let modelName: String

        // A custom-model child runs on its parent's server and model, which have no effort or fast mode.
        if let custom {
          guard call.arguments["model"] == nil, call.arguments["effort"] == nil else { throw ToolFailure("This session runs on \(custom.modelId), so its sessions do too; leave out model and effort.") }

          settings = SessionSettings(permissionMode: caller.permissionMode)
          modelName = custom.modelId
        } else {
          var model = caller.modelInfo

          if let name = call.arguments["model"]?.string {
            let models = caller.initializeInfo?.models ?? []
            model = models.first { [$0.value, $0.displayName].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            guard model != nil else { throw ToolFailure("Unknown model \(name). Choose one of: \(models.map(\.value).joined(separator: ", ")).") }
          }

          let levels = model?.supportedEffortLevels ?? []
          var effort = caller.effort.flatMap { levels.contains($0) ? $0 : nil }

          if let level = call.arguments["effort"]?.string {
            guard levels.contains(level) else { throw ToolFailure("This model does not take effort \(level). Choose one of: \(levels.joined(separator: ", ")).") }
            effort = level
          }

          settings = SessionSettings(model: model?.value ?? caller.model, effort: effort, permissionMode: caller.permissionMode, fastMode: caller.fastMode && model?.supportsFastMode == true)
          modelName = model?.displayName ?? settings.model ?? "the default model"
        }

        let child = try await app.workspace.start(in: session.workingDirectory, parent: session, settings: settings, customModel: custom, configure: GeneralSettings.configureLaunch)
        let title = call.arguments["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let title, !title.isEmpty { try app.workspace.rename(child, to: title) }

        _ = try await child.live?.send(prompt)
        return "Started \(child.rowTitle) (\(child.id)) on \(modelName); it is working on the prompt."
      },
      tool("list_sessions", "Lists this project's other conversations, most recent first, with the ids archive_session and unarchive_session take.", ["include_archived": ["type": "boolean", "description": "Also list archived conversations; false when left out."]], optional: ["include_archived"]) { call, session in
        let archived = call.arguments["include_archived"]?.bool == true
        let others = (session.project?.sessions ?? []).filter { $0 !== session && $0.agent == nil && listsSession($0, archived: archived) }.sorted { $0.lastActive > $1.lastActive }
        guard !others.isEmpty else { return "No other conversations." }

        return HostToolResult(others.map { other in
          let marks = [other.isWorkingForTools ? "working" : "idle", other.isArchived ? "archived" : nil, other.isPinned ? "pinned" : nil].compactMap { $0 }
          return "- \(other.id): \(other.rowTitle) (\(marks.joined(separator: ", ")); last active \(other.lastActive.formatted(.iso8601)))"
        }.joined(separator: "\n"))
      },
      tool("archive_session", "Archives a conversation, which hides it from session lists until unarchive_session restores it; call it only after the user asked to archive that conversation.", ["session_id": ["type": "string", "description": "An id from list_sessions, or \"self\" for this conversation."]], asksPermission: true) { [weak app] call, session in
        let target = try targetSession(call, session, app: app)
        guard let app else { throw ToolFailure("Theseus is quitting.") }
        guard !target.isArchived else { return "\(target.rowTitle) is already archived." }
        guard !target.isPinned else { throw ToolFailure("\(target.rowTitle) is pinned, so it stays until the user unpins it.") }
        guard target === session || !target.isWorkingForTools else { throw ToolFailure("\(target.rowTitle) is still working; archive it once it is idle.") }

        try app.workspace.setArchived(target, true)
        return "Archived \(target.rowTitle)."
      },
      tool("unarchive_session", "Restores an archived conversation to session lists.", ["session_id": ["type": "string", "description": "An id from list_sessions with include_archived."]], asksPermission: true) { [weak app] call, session in
        let target = try targetSession(call, session, app: app)
        guard let app else { throw ToolFailure("Theseus is quitting.") }
        guard target.isArchived else { return "\(target.rowTitle) is not archived." }

        try app.workspace.setArchived(target, false)
        return "Restored \(target.rowTitle)."
      },
      tool("show_pane", "Opens a pane of this conversation's window without taking the keyboard: the Viewer, the Activity panel listing what this conversation changed and ran, the bottom panel of servers and terminals, the files sidebar or it narrowed to changed files, or the sessions sidebar.", pane) { [weak app] call, session in
        try setPane(call, session, shown: true, app: app)
      },
      tool("close_pane", "Closes a pane of this conversation's window.", pane) { [weak app] call, session in
        try setPane(call, session, shown: false, app: app)
      },
      tool("get_usage", "Reports how much of the plan's usage limits is used and this session's tokens per model.") { _, session in
        usageReport(try await live(session).engine.usage())
      },
      tool("list_mcp_servers", "Lists this session's MCP servers with their status (connected, failed, needs-auth, pending or disabled) and tool counts.") { _, session in
        let servers = try await live(session).engine.mcpStatus()
        guard !servers.isEmpty else { return "No MCP servers." }

        return HostToolResult(servers.map { server in
          let tools = server.tools.map { ", \($0.count) tools" } ?? ""
          return "- \(server.name): \(server.status)\(tools)" + (server.error.map { ". \($0)" } ?? "")
        }.joined(separator: "\n"))
      },
      tool("export_transcript", "Writes this conversation's prompts, replies and one line per tool call to a new Markdown file.", path) { call, session in
        let url = FilePaths.resolve(try call.string("path"), in: session.workingDirectory)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ToolFailure("\(url.path) already exists.") }

        try transcriptMarkdown(session.transcript).write(to: url, atomically: true, encoding: .utf8)
        return "Wrote the transcript to \(url.path)."
      },
      tool("keep_awake", "Keeps the Mac from idle sleep until this session's turn and its background agents finish.", ["reason": ["type": "string", "description": "One sentence on why sleep would cut the work off."]]) { call, session in
        try keepAwake(session, reason: try call.string("reason"))
        return "The Mac stays awake until this session goes idle."
      }
    ]

    return [HostServer(name: serverName, tools: tools), BrowserTools.server(for: session, app: app), WidgetTools.server(for: session)]
  }
}

/// Plan limits and the session's tokens per model as get_usage reports them. Costs are left out: a subscription is not billed them.
private func usageReport(_ usage: PlanUsage) -> HostToolResult {
  var lines = ["Plan: \(usage.subscriptionType ?? "unknown")."]
  lines.append(usage.rateLimitsAvailable ? "Limits:" : "Plan limits are not available.")

  for limit in usage.limits where usage.rateLimitsAvailable {
    let name = [limit.kind, limit.scopeName.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
    lines.append("- \(name): \(Int(limit.percent.rounded()))% used" + (limit.resetsAt.map { ", resets \($0)" } ?? ""))
  }

  lines.append("This session:")

  if case .object(let models) = usage.raw["session"]?["model_usage"] ?? .null {
    for (model, tokens) in models.sorted(by: { $0.key < $1.key }) {
      let counts = [("inputTokens", "input"), ("outputTokens", "output"), ("cacheReadInputTokens", "cache read"), ("cacheCreationInputTokens", "cache write")].map { key, name in "\(tokens[key]?.int ?? 0) \(name)" }
      lines.append("- \(model): \(counts.joined(separator: ", ")) tokens")
    }
  }

  lines.append("- \(usage.session.totalLinesAdded) lines added, \(usage.session.totalLinesRemoved) removed")
  return HostToolResult(lines.joined(separator: "\n"))
}

/// The sessions holding an idle-sleep assertion, so a second call while one is held adds nothing.
@MainActor private var awakeSessions: Set<String> = []

/// Holds an assertion against idle sleep, checked every 30 seconds and released once the session's turn and background agents are done or it closes.
@MainActor
private func keepAwake(_ session: Session, reason: String) throws {
  guard !awakeSessions.contains(session.id) else { return }

  var assertion: IOPMAssertionID = 0
  guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertion) == kIOReturnSuccess else {
    throw ToolFailure("macOS refused to keep the Mac awake.")
  }

  let id = session.id
  awakeSessions.insert(id)

  Task { @MainActor [weak session] in
    repeat {
      do {
        try await Task.sleep(for: .seconds(30))
      } catch {
        break
      }
    } while session?.shouldStayAwake == true

    IOPMAssertionRelease(assertion)
    awakeSessions.remove(id)
  }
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
