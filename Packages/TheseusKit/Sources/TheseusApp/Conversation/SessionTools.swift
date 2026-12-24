import ClaudeEngine
import ClaudeWorkspace
import IOKit.pwr_mgt
import TheseusCore
import ToolPages
import UserNotifications

/// The host tools that act on the session and its conversation: its model, effort and modes, its title and window, the
/// project's other conversations, and what it reports.
@MainActor
enum SessionTools {
  static func tools(for session: Session, services: AppServices) -> [HostTool] {
    let path = HostTools.path
    let pane: [String: JSONValue] = ["pane": ["type": "string", "enum": .array(ProjectWindowController.Pane.allCases.map { .string($0.rawValue) })]]

    return [
      hostTool("notify", "Posts a macOS notification that brings the user back to this conversation when clicked.", ["title": ["type": "string"], "body": ["type": "string"]], for: session) { call, session in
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
      hostTool("set_model", "Switches this session's model from the next request on.", ["model": ["type": "string", "description": "A model id or alias, such as opus or sonnet."]], for: session) { call, session in
        let live = try claudeLive(session)
        let model = try Self.model(named: try call.string("model"), in: live)

        try await live.setModel(model.value)
        return "Model set to \(model.displayName)."
      },
      hostTool("set_effort", "Changes this session's reasoning effort.", ["level": ["type": "string", "description": "low, medium, high, xhigh or max, as the model supports."]], for: session) { call, session in
        let live = try claudeLive(session)
        let level = try call.string("level")
        try checkEffort(level, in: live.modelInfo?.supportedEffortLevels ?? [])

        try await live.setEffort(level)
        return "Effort set to \(effortName(level))."
      },
      hostTool("set_fast_mode", "Turns this session's fast mode on or off.", ["enabled": ["type": "boolean"]], for: session) { call, session in
        let live = try claudeLive(session)
        guard let enabled = call.arguments["enabled"]?.bool else { throw ToolFailure("enabled must be true or false.") }
        guard !enabled || live.modelInfo?.supportsFastMode == true else { throw ToolFailure("This model does not support fast mode.") }

        try await live.setFastMode(enabled)
        return "Fast mode \(enabled ? "on" : "off")."
      },
      hostTool("set_permission_mode", "Asks the user to switch this session's permission mode.", ["mode": ["type": "string", "enum": ["default", "acceptEdits", "plan", "auto"]], "reason": ["type": "string", "description": "One sentence the user reads before approving."]], optional: ["reason"], asksPermission: true, for: session) { call, session in
        guard call.wasAllowed else { throw ToolFailure("Changing permission mode needs the user's approval in Theseus.") }

        let live = try live(session)
        let mode = PermissionMode(rawValue: try call.string("mode"))
        guard [.default, .acceptEdits, .plan, .auto].contains(mode) else { throw ToolFailure("Choose default, acceptEdits, plan or auto.") }
        guard mode != .auto || (session.customModel == nil && live.modelInfo?.supportsAutoMode == true) else { throw ToolFailure("This model does not support auto mode.") }

        try await live.setPermissionMode(mode)
        return "Permission mode set to \(modeName(mode))."
      },
      hostTool("wrap_up", "Puts a recap of this turn's work under the turn, with one question and reply buttons when the user has a decision to make.", ["recap": ["type": "string", "description": "Two or three sentences to the user: what is now true or changed, and what is not done or not verified."], "ask": ["type": "string", "description": "One short question the user must answer, if any, about text already written in this turn's replies."], "actions": ["type": "array", "items": ["type": "string"], "maxItems": 2, "description": "With ask: one to three word answers the user can click, your recommendation first."]], optional: ["ask", "actions"], for: session) { _, _ in
        "Recorded. End the turn with a short closing message saying what changed."
      },
      hostTool("set_title", "Renames this conversation in Theseus's window title and session lists.", ["title": ["type": "string"]], for: session) { [weak services] call, session in
        let title = try call.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let services else { throw ToolFailure("Theseus is quitting.") }

        try services.workspace.rename(session, to: title.isEmpty ? nil : title)
        return title.isEmpty ? "Title cleared." : "Title set to \(title)."
      },
      hostTool("start_session", "Starts a conversation nested under this one in the sidebar and sends it a prompt; it sees nothing of this conversation, so the prompt must be a complete brief.", ["prompt": ["type": "string"], "title": ["type": "string", "description": "Its name in session lists."], "model": ["type": "string", "description": "A model id or alias, such as opus or sonnet; this session's model when left out."], "effort": ["type": "string", "description": "low, medium, high, xhigh or max; this session's effort when left out."]], optional: ["title", "model", "effort"], for: session) { [weak services] call, session in
        let caller = try live(session)
        let prompt = try call.string("prompt")
        guard let services else { throw ToolFailure("Theseus is quitting.") }

        let custom = session.customModel
        let settings: SessionSettings
        let modelName: String

        // A custom-model child runs on its parent's server and model, which have no effort or fast mode.
        if let custom {
          guard call.arguments["model"] == nil, call.arguments["effort"] == nil else { throw ToolFailure("This session runs on \(custom.modelId), so its sessions do too; leave out model and effort.") }

          settings = SessionSettings(permissionMode: caller.applied.permissionMode)
          modelName = custom.modelId
        } else {
          var model = caller.modelInfo

          if let name = call.arguments["model"]?.string { model = try Self.model(named: name, in: caller) }

          let levels = model?.supportedEffortLevels ?? []
          var effort = caller.applied.effort.flatMap { levels.contains($0) ? $0 : nil }

          if let level = call.arguments["effort"]?.string {
            try checkEffort(level, in: levels)
            effort = level
          }

          settings = SessionSettings(model: model?.value ?? caller.applied.model, effort: effort, permissionMode: caller.applied.permissionMode, fastMode: caller.applied.fastMode == true && model?.supportsFastMode == true)
          modelName = model?.displayName ?? settings.model ?? "the default model"
        }

        let child = try await services.workspace.start(in: session.workingDirectory, parent: session, settings: settings, customModel: custom, configure: SessionOptions.configureLaunch)
        let title = call.arguments["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let title, !title.isEmpty { try services.workspace.rename(child, to: title) }

        _ = try await child.live?.send(prompt)
        return "Started \(child.rowTitle) (\(child.id)) on \(modelName); it is working on the prompt."
      },
      hostTool("list_sessions", "Lists this project's other conversations, most recent first, with the ids archive_session and unarchive_session take.", ["include_archived": ["type": "boolean", "description": "Also list archived conversations; false when left out."]], optional: ["include_archived"], for: session) { call, session in
        let archived = call.arguments["include_archived"]?.bool == true
        let others = (session.project?.sessions ?? []).filter { $0 !== session && $0.agent == nil && listsSession($0, archived: archived) }.sorted { $0.lastActive > $1.lastActive }
        guard !others.isEmpty else { return "No other conversations." }

        return HostToolResult(others.map { other in
          let marks = [other.activityState.isBusy ? "working" : "idle", other.isArchived ? "archived" : nil, other.isPinned ? "pinned" : nil].compactMap { $0 }
          return "- \(other.id): \(other.rowTitle) (\(marks.joined(separator: ", ")); last active \(other.lastActive.formatted(.iso8601)))"
        }.joined(separator: "\n"))
      },
      hostTool("archive_session", "Archives a conversation, which hides it from session lists until unarchive_session restores it; call it only after the user asked to archive that conversation.", ["session_id": ["type": "string", "description": "An id from list_sessions, or \"self\" for this conversation."]], asksPermission: true, for: session) { [weak services] call, session in
        let target = try targetSession(call, session, services: services)
        guard let services else { throw ToolFailure("Theseus is quitting.") }
        guard !target.isArchived else { return "\(target.rowTitle) is already archived." }
        guard !target.isPinned else { throw ToolFailure("\(target.rowTitle) is pinned, so it stays until the user unpins it.") }
        guard target === session || !target.activityState.isBusy else { throw ToolFailure("\(target.rowTitle) is still working; archive it once it is idle.") }

        try services.workspace.setArchived(target, true)
        return "Archived \(target.rowTitle)."
      },
      hostTool("unarchive_session", "Restores an archived conversation to session lists.", ["session_id": ["type": "string", "description": "An id from list_sessions with include_archived."]], asksPermission: true, for: session) { [weak services] call, session in
        let target = try targetSession(call, session, services: services)
        guard let services else { throw ToolFailure("Theseus is quitting.") }
        guard target.isArchived else { return "\(target.rowTitle) is not archived." }

        try services.workspace.setArchived(target, false)
        return "Restored \(target.rowTitle)."
      },
      hostTool("show_pane", "Opens a pane of this conversation's window without taking the keyboard: the Viewer, the Activity panel listing what this conversation changed and ran, the bottom panel of servers and terminals, the files sidebar or it narrowed to changed files, or the sessions sidebar.", pane, for: session) { [weak services] call, session in
        try setPane(call, session, shown: true, services: services)
      },
      hostTool("close_pane", "Closes a pane of this conversation's window.", pane, for: session) { [weak services] call, session in
        try setPane(call, session, shown: false, services: services)
      },
      hostTool("get_usage", "Reports how much of the plan's usage limits is used and this session's tokens per model.", for: session) { _, session in
        let live = try live(session)
        return usageReport(try await live.engine.usage(), plan: live.initializeInfo?.account.subscriptionType)
      },
      hostTool("list_mcp_servers", "Lists this session's MCP servers with their status (connected, failed, needs-auth, pending or disabled) and tool counts.", for: session) { _, session in
        let servers = try await live(session).engine.mcpStatus()
        guard !servers.isEmpty else { return "No MCP servers." }

        return HostToolResult(servers.map { server in
          let tools = server.tools.map { ", \($0.count) tools" } ?? ""
          return "- \(server.name): \(server.status)\(tools)" + (server.error.map { ". \($0)" } ?? "")
        }.joined(separator: "\n"))
      },
      hostTool("export_transcript", "Writes this conversation's prompts, replies and one line per tool call to a new Markdown file.", path, for: session) { call, session in
        let url = FilePaths.resolve(try call.string("path"), in: session.workingDirectory)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ToolFailure("\(url.path) already exists.") }

        try transcriptMarkdown(session.transcript).write(to: url, atomically: true, encoding: .utf8)
        return "Wrote the transcript to \(url.path)."
      },
      hostTool("keep_awake", "Keeps the Mac from idle sleep until this session's turn and its background agents finish.", ["reason": ["type": "string", "description": "One sentence on why sleep would cut the work off."]], for: session) { call, session in
        try keepAwake(session, reason: try call.string("reason"))
        return "The Mac stays awake until this session goes idle."
      }
    ]
  }

  private static func live(_ session: Session) throws -> LiveSession {
    guard let live = session.live, live.isRunning else { throw ToolFailure("The session is not running.") }
    return live
  }

  /// A custom-model session's model, effort and fast mode are fixed by its server launch.
  private static func claudeLive(_ session: Session) throws -> LiveSession {
    if let custom = session.customModel { throw ToolFailure("This session runs on \(custom.modelId), whose model, effort and fast mode can't change.") }

    return try live(session)
  }

  /// The model of `live`'s that `name` names, by value or display name in any case.
  private static func model(named name: String, in live: LiveSession) throws -> InitializeInfo.Model {
    let models = live.initializeInfo?.models ?? []
    guard let model = models.first(where: { [$0.value, $0.displayName].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) else {
      throw ToolFailure("Unknown model \(name). Choose one of: \(models.map(\.value).joined(separator: ", ")).")
    }

    return model
  }

  private static func checkEffort(_ level: String, in levels: [String]) throws {
    guard levels.contains(level) else { throw ToolFailure("This model does not take effort \(level). Choose one of: \(levels.joined(separator: ", ")).") }
  }

  private static func setPane(_ call: HostToolCall, _ session: Session, shown: Bool, services: AppServices?) throws -> HostToolResult {
    let conversation = try HostTools.conversation(for: session, services: services)
    guard let pane = ProjectWindowController.Pane(rawValue: try call.string("pane")) else { throw ToolFailure("No pane named \(try call.string("pane")).") }

    conversation.projectWindow.setPane(pane, shown: shown, for: conversation)
    let open = ProjectWindowController.Pane.allCases.filter { conversation.projectWindow.isShown($0, for: conversation) }.map(\.rawValue)
    return "Open panes: \(open.isEmpty ? "none" : open.joined(separator: ", "))."
  }

  private static func targetSession(_ call: HostToolCall, _ session: Session, services: AppServices?) throws -> Session {
    let id = try call.string("session_id")

    if id == "self" { return session }

    guard let target = services?.workspace.session(id), target.agent == nil else { throw ToolFailure("No conversation has the id \(id); list_sessions gives the ids.") }
    return target
  }

  /// Plan limits and the session's tokens per model as get_usage reports them. Costs are left out: a subscription is not billed them.
  private static func usageReport(_ usage: PlanUsage, plan: String?) -> HostToolResult {
    var lines = ["Plan: \(plan ?? "unknown")."]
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
  private static var awakeSessions: Set<String> = []

  /// Holds an assertion against idle sleep, checked every 30 seconds and released once the session's turn and background agents are done or it closes.
  private static func keepAwake(_ session: Session, reason: String) throws {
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
}
