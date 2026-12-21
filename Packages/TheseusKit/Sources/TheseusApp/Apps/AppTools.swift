import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// The only tools an app's conversation gets: `build`, the data tools, and the page tools on the app's windows, named window-1,
/// window-2 and so on in the order the app declares them.
@MainActor
enum AppTools {
  static let serverName = "app"

  /// The system prompt of every conversation in the library, from AppGuide.md in Theseus's bundle.
  static let guide: String = {
    guard let url = Bundle.main.url(forResource: "AppGuide", withExtension: "md") else {
      log.error("AppGuide.md is missing from Theseus.app")
      return "AppGuide.md is missing from Theseus.app, so you have no guide to building this app. Tell the user so before anything else."
    }

    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      log.error("Could not read AppGuide.md: \(error.localizedDescription, privacy: .public)")
      return "AppGuide.md did not read (\(error.localizedDescription)), so you have no guide to building this app. Tell the user so before anything else."
    }
  }()

  static func server(for session: Session, services: AppServices) -> HostServer {
    let folder = LocalArtifact.canonicalFolder(session.workingDirectory)

    let build = hostTool("build", "Builds the app's Swift files now and loads them into its windows, taking in artifact.json, and replies with the compiler's errors or the app's windows and what its collections hold.", for: session) { [weak services] _, _ in
      guard let services else { throw ToolFailure("Theseus is quitting.") }

      return HostToolResult(try await self.build(folder, services: services))
    }

    let context = hostTool("tabs_context", "Lists the app's windows with the ids the other tools take as tabId.", for: session) { [weak services] _, _ in
      guard let services else { throw ToolFailure("Theseus is quitting.") }

      let windows = try self.windows(of: folder, services: services)
      guard !windows.isEmpty else { return "The app shows no window yet; call build." }

      return HostToolResult(windows.map { "- \($0.id): \($0.title)" }.joined(separator: "\n"))
    }

    let page = PageTools.tools.map { tool in
      let definition = BrowserTools.definition(for: tool)

      return hostTool(tool.rawValue, definition.description, definition.properties, optional: definition.optional, for: session) { [weak services] call, _ in
        guard let services else { throw ToolFailure("Theseus is quitting.") }

        return try await run(tool, call.arguments, in: folder, services: services)
      }
    }

    return HostServer(name: serverName, tools: [build, context] + dataTools(for: session, in: folder, services: services) + page)
  }

  private struct Window {
    let id: String
    let title: String
    let scene: RunnerScene
  }

  /// The windows the running build declares, or one window for its first tab when it declares none, as the app's shell shows them.
  private static func windows(of folder: URL, services: AppServices) throws -> [Window] {
    guard let loaded = services.extensionLoader.loadedExtension(at: ExtensionRegistry.key(for: folder)), let contents = loaded.contents else { return [] }

    let surface: RunnerScene.Surface = contents.windows.isEmpty ? .tab : .window
    let items = contents.windows.isEmpty ? Array(contents.tabs.prefix(1)) : contents.windows

    return items.enumerated().map { index, item in
      Window(id: "window-\(index + 1)", title: item.title.isEmpty ? loaded.name : item.title, scene: RunnerScene(artifact: loaded.id, surface: surface, item: item.id, window: "app", page: ""))
    }
  }

  private static func run(_ tool: BrowserTools.Tool, _ input: JSONValue, in folder: URL, services: AppServices) async throws -> HostToolResult {
    let loader = services.extensionLoader
    // Only an app the user vouched for reaches Claude as page text or pictures; any other may be written by someone else.
    guard loader.trust.isVouched(folder) else { throw ToolFailure("Claude's page tools are unavailable for app \(LocalArtifact.id(for: folder)).") }
    guard loader.isAppConnected(folder), let loaded = loader.loadedExtension(at: ExtensionRegistry.key(for: folder)) else { throw ToolFailure("The app is not running; call build to open it.") }

    let id = input["tabId"]?.string ?? "window-1"
    guard let window = try windows(of: folder, services: services).first(where: { $0.id == id }) else { throw ToolFailure("The app has no window \(id); tabs_context lists them.") }

    let driver = SceneDriver(name: "Window \(id)", heading: window.title, loaded: loaded, clipboard: nil) { action in
      try await loader.runner(for: folder).act(action, on: window.scene)
    }

    return try await loader.withSettled(loaded) { errors in
      var result = try await driver.perform(tool, input)

      if !errors.isEmpty { result.text = "The newest build failed, and the build before it still runs in the app's windows:\n\(LoadedExtension.text(errors))\n\nThis is from the build before:\n\(result.text)" }

      return result
    }
  }

  /// Opens the app when it is not running, builds its newest sources even while the turn holds builds, and says what came of it.
  private static func build(_ folder: URL, services: AppServices) async throws -> String {
    let loader = services.extensionLoader
    var notes = try await services.appHost.updateIcon(of: folder).map { "artifact.json: \($0)" }
    let pending = loader.trust.pendingGrantLines(of: folder)

    services.appSessions.refreshCard(for: folder)

    if !pending.isEmpty { notes.append("artifact.json asks for more than the app was granted, so the user sees a card in this panel to allow it. Until they do, the app runs without:\n" + pending.map { "- \($0)" }.joined(separator: "\n")) }

    guard !ExtensionSources.files(in: folder).isEmpty else { return (notes + ["The app has no Swift files yet, so there is nothing to build."]).joined(separator: "\n\n") }

    if !loader.isAppConnected(folder) {
      try await services.appHost.open(folder)

      for _ in 0..<300 where !loader.isAppConnected(folder) {
        try await Task.sleep(for: .milliseconds(100))
      }
    }

    guard let loaded = loader.loadedExtension(at: ExtensionRegistry.key(for: folder)), loader.isAppConnected(folder) else { throw ToolFailure("The app did not connect to Theseus.") }

    return try await loader.withSettled(loaded, evenIfHeld: true) { errors in
      guard errors.isEmpty else { return (notes + ["The build failed, and the build before it still runs in the app's windows:\n\(LoadedExtension.text(errors))"]).joined(separator: "\n\n") }

      let windows = try windows(of: folder, services: services)
      var lines = ["Built and loaded."]

      lines.append(windows.isEmpty ? "It declares no window." : "Windows:\n" + windows.map { "- \($0.id): \($0.title)" }.joined(separator: "\n"))

      if let report = describe(try await loader.loadReport(of: folder)) { lines.append(report) }

      return (notes + [lines.joined(separator: "\n")]).joined(separator: "\n\n")
    }
  }
}
