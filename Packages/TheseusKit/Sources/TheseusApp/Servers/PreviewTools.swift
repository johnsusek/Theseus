import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI
import ToolPages

/// The browser server's tools that start, list and stop this project's dev servers from .claude/launch.json and open what they
/// serve in the Viewer.
@MainActor
enum PreviewTools {
  enum Tool: String, CaseIterable {
    case start = "preview_start"
    case stop = "preview_stop"
    case list = "preview_list"
    case logs = "preview_logs"
  }

  static func tools(for session: Session, services: AppServices, toolbox: BrowserToolbox) -> [HostTool] {
    Tool.allCases.map { BrowserTools.tool($0.rawValue, definition(for: $0), for: session, services: services, toolbox: toolbox) }
  }

  private static func definition(for tool: Tool) -> BrowserTools.Definition {
    switch tool {
    case .start:
      return BrowserTools.Definition(description: "Starts a dev server by its name in .claude/launch.json and opens it in the Viewer, or opens `url` when no server is needed.", properties: [
        "name": ["type": "string", "description": "A configuration's name in .claude/launch.json."],
        "url": ["type": "string", "description": "An address or a file path to open instead, absolute or relative to the working directory."]
      ], optional: ["name", "url"])
    case .stop:
      return BrowserTools.Definition(description: "Stops a dev server that preview_start or the user started.", properties: ["serverId": ["type": "string"]])
    case .list:
      return BrowserTools.Definition(description: "Lists this project's dev servers that preview_start or the user started, and the configurations launch.json offers.")
    case .logs:
      return BrowserTools.Definition(description: "Returns the end of a dev server's output.", properties: [
        "serverId": ["type": "string"],
        "lines": ["type": "integer", "minimum": 0, "description": "How many lines, 50 when left out."],
        "level": ["type": "string", "enum": ["all", "error"], "description": "error keeps only lines containing error, exception, failed or fatal."],
        "search": ["type": "string", "description": "Keeps only lines containing this text."]
      ], optional: ["lines", "level", "search"])
    }
  }

  static func run(_ tool: Tool, _ input: JSONValue, in conversation: ConversationController, servers: PreviewServers) async throws -> HostToolResult {
    switch tool {
    case .start:
      return try await start(input, in: conversation, servers: servers)
    case .stop:
      let server = try servers.server(try input.string("serverId"), in: conversation.folder)

      servers.stop(server)
      return "Stopped \(server.name)."
    case .list:
      let project = conversation.folder
      let lines = servers.runs.compactMap { run -> String? in
        guard run.project == project.standardizedFileURL, let url = run.url else { return nil }

        return "\(run.id)  \(run.name)  \(url.absoluteString)  \(run.ending ?? "running")"
      }
      let offered: String

      // A missing or malformed launch.json says so in the reply, with how to write one.
      do {
        let names = try LaunchFiles(project).configurations().map(\.name)
        offered = "launch.json offers: \(names.isEmpty ? "nothing" : names.joined(separator: ", "))"
      } catch {
        offered = error.localizedDescription
      }

      return HostToolResult((lines.isEmpty ? ["No servers started."] : ["serverId  name  address  state"] + lines).joined(separator: "\n") + "\n" + offered)
    case .logs:
      let server = try servers.server(try input.string("serverId"), in: conversation.folder)
      // checkCounts has turned away a count below zero.
      guard let lines = (input["lines"] ?? 50).int else { throw ToolFailure("lines must be a nonnegative integer.") }

      return HostToolResult(await ServerLog(server.log).tail(lines: lines, onlyErrors: input["level"]?.string == "error", search: input["search"]?.string))
    }
  }

  private static func start(_ input: JSONValue, in conversation: ConversationController, servers: PreviewServers) async throws -> HostToolResult {
    let project = conversation.folder
    var started = ""
    let address: String

    if let configuration = input["name"]?.string {
      let server = try await servers.start(configuration, in: project) { name, command, directory, environment in
        try await approve(name, command: command, directory: directory, environment: environment, in: conversation)
      }

      guard let url = server.url else { throw ToolFailure("\(configuration) has no preview address.") }

      started = "\(configuration) is running as \(server.id). "
      address = url.absoluteString
    } else {
      address = try input.string("url")
    }

    // A page of the same site is loaded where that site shows; anything else gets a tab of its own unless the one in front is blank.
    guard conversation.window != nil else { throw ToolFailure.windowClosed }
    guard let target = BrowserAddress.url(from: address, in: project) else { throw ToolFailure("\(address) is not an address.") }

    let viewer = conversation.viewer
    let isFront = conversation.isShown
    let tab = viewer.livePages.page(showing: target, isUsers: false, selecting: isFront)

    viewer.bring(tab, selecting: isFront)

    if isFront { viewer.show() }

    let loaded = try await BrowserToolbox.load(address, in: tab, viewer: viewer, for: conversation)
    // Sharp at the width the transcript's card draws it.
    let thumbnail = try await tab.picture(scale: min(2, 840 / max(tab.webView.bounds.width, 1)))

    return HostToolResult("\(started)\(loaded)\n" + (isFront ? "The user sees it in the Viewer." : "It opened in a Viewer tab behind the one the user sees."), images: [thumbnail.image], meta: [pageAddressKey: .string(tab.url?.absoluteString ?? address)])
  }

  private static func approve(_ name: String, command: [String], directory: URL, environment: [String: String], in conversation: ConversationController) async throws {
    guard let window = conversation.window else { throw ToolFailure.windowClosed }

    var detail = command.map { String(reflecting: $0) }.joined(separator: " ") + "\n\n" + directory.path

    if !environment.isEmpty {
      detail += "\n\n" + String(localized: .serverEnvironmentOverrides(variables: environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")))
    }

    window.makeKeyAndOrderFront(nil)
    try Task.checkCancellation()
    guard await confirm(String(localized: .serverApproveStart(server: name)), detail: detail, confirm: String(localized: .serverStart), on: window) else { throw ToolFailure("The user did not approve starting \(name).") }
  }
}
