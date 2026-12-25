import AppKit
import AppletHost
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import ToolPages

/// The only tools an applet's conversation gets: `build`, the data tools, and the page tools on the applet's windows, named window-1,
/// window-2 and so on in the order the applet declares them.
@MainActor
enum AppletTools {
  static let serverName = "applet"

  /// The system prompt of every applet conversation, from AppletGuide.md in the agent's bundle, followed by the Mac conventions.
  static let guide: String = {
    guard let url = Bundle.module.url(forResource: "AppletGuide", withExtension: "md") else {
      log.error("AppletGuide.md is missing from the agent")
      return "AppletGuide.md is missing from Theseus's agent, so you have no guide to building this applet. Tell the user so before anything else."
    }

    do {
      return try String(contentsOf: url, encoding: .utf8) + "\n\n" + TheseusPlugin.appletDesign
    } catch {
      log.error("Could not read AppletGuide.md: \(error.localizedDescription, privacy: .public)")
      return "AppletGuide.md did not read (\(error.localizedDescription)), so you have no guide to building this applet. Tell the user so before anything else."
    }
  }()

  static func server(for session: Session, agent: AppletAgent) -> HostServer {
    let folder = LocalArtifact.canonicalFolder(session.workingDirectory)
    let id = AppletBundle.id(of: folder)

    let build = hostTool("build", "Builds the applet's Swift files now and loads them into its windows, taking in applet.json, and replies with the compiler's errors or the applet's windows and what its collections hold.", for: session) { [weak agent] _, _ in
      guard let agent else { throw ToolFailure("The agent is quitting.") }

      return HostToolResult(try await self.build(folder, agent: agent))
    }

    let context = hostTool("tabs_context", "Lists the applet's windows with the ids the other tools take as tabId.", for: session) { [weak agent] _, _ in
      guard let host = agent?.host else { throw ToolFailure("The agent is quitting.") }
      guard host.isConnected(id) else { return "The applet shows no window yet; call build." }

      let windows = self.windows(try await host.settle(id, evenIfHeld: false), of: folder)
      guard !windows.isEmpty else { return "The applet shows no window yet; call build." }

      return HostToolResult(windows.map { "- \($0.id): \($0.title)" }.joined(separator: "\n"))
    }

    let page = PageTools.tools.map { tool in
      let definition = BrowserTools.definition(for: tool)

      return hostTool(tool.rawValue, definition.description, definition.properties, optional: definition.optional, for: session) { [weak agent] call, _ in
        guard let host = agent?.host else { throw ToolFailure("The agent is quitting.") }

        return try await run(tool, call.arguments, in: folder, host: host)
      }
    }

    return HostServer(name: serverName, tools: [build, context] + dataTools(for: session, in: folder, agent: agent) + page)
  }

  private struct Window {
    let id: String
    let title: String
    let scene: RunnerScene
  }

  /// The windows the running build declares, or one window for its first tab when it declares none, as the applet's shell shows them.
  private static func windows(_ settled: ControlSettled, of folder: URL) -> [Window] {
    let contents = settled.contents
    let surface: RunnerScene.Surface = contents.windows.isEmpty ? .tab : .window
    let items = contents.windows.isEmpty ? Array(contents.tabs.prefix(1)) : contents.windows

    return items.enumerated().map { index, item in
      Window(id: "window-\(index + 1)", title: item.title.isEmpty ? settled.name : item.title, scene: RunnerScene(applet: LocalArtifact.id(for: folder), surface: surface, item: item.id, window: "applet", page: ""))
    }
  }

  private static func run(_ tool: BrowserTools.Tool, _ input: JSONValue, in folder: URL, host: DockHost) async throws -> HostToolResult {
    let id = AppletBundle.id(of: folder)
    // Only an applet the person vouched for reaches Claude as page text or pictures; any other may be written by someone else.
    guard host.decisions.readable?.isVouched(folder) == true else { throw ToolFailure("Claude's page tools are unavailable for applet \(LocalArtifact.id(for: folder)).") }
    guard host.isConnected(id) else { throw ToolFailure("The applet is not running; call build to open it.") }

    let settled = try await host.settle(id, evenIfHeld: false)
    let tab = input["tabId"]?.string ?? "window-1"
    guard let window = windows(settled, of: folder).first(where: { $0.id == tab }) else { throw ToolFailure("The applet has no window \(tab); tabs_context lists them.") }

    let driver = SceneDriver(name: "Window \(tab)", heading: window.title, console: { try host.console(id) }, clipboard: nil) { action in
      try JSONDecoder().decode(RunnerAnswer.self, from: try await host.act(id, scene: window.scene.id, action: action))
    }
    var result = try await driver.perform(tool, input)

    if !settled.errors.isEmpty { result.text = "The newest build failed, and the build before it still runs in the applet's windows:\n\(settled.errors)\n\nThis is from the build before:\n\(result.text)" }

    return result
  }

  /// Opens the applet when it is not running, builds its newest sources even while the turn holds builds, and says what came of it.
  private static func build(_ folder: URL, agent: AppletAgent) async throws -> String {
    let host = agent.host
    let id = AppletBundle.id(of: folder)
    var notes = try await agent.bundles.updateIcon(of: folder).map { "applet.json: \($0)" }
    let pending = agent.sessions.pendingGrantLines(of: folder)

    agent.sessions.refreshCards(for: folder)

    if !pending.isEmpty { notes.append("applet.json asks for more than the applet was granted, so the user sees a card in this panel to allow it. Until they do, the applet runs without:\n" + pending.map { "- \($0)" }.joined(separator: "\n")) }

    guard !AppletSources.files(in: folder).isEmpty else { return (notes + ["The applet has no Swift files yet, so there is nothing to build."]).joined(separator: "\n\n") }

    if !host.isConnected(id) { try await agent.bundles.open(folder) }

    let settled = try await host.settle(id, evenIfHeld: true)
    guard settled.errors.isEmpty else { return (notes + ["The build failed, and the build before it still runs in the applet's windows:\n\(settled.errors)"]).joined(separator: "\n\n") }

    let windows = windows(settled, of: folder)
    var lines = ["Built and loaded."]

    lines.append(windows.isEmpty ? "It declares no window." : "Windows:\n" + windows.map { "- \($0.id): \($0.title)" }.joined(separator: "\n"))

    if let report = describe(try await loadReport(id, host: host)) { lines.append(report) }

    return (notes + [lines.joined(separator: "\n")]).joined(separator: "\n\n")
  }

  static func loadReport(_ id: String, host: DockHost) async throws -> AppletLoadReport { try JSONDecoder().decode(AppletLoadReport.self, from: try await host.loadReport(id)) }
}
