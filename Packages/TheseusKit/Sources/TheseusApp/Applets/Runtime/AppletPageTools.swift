import ClaudeEngine
import TheseusCore
import ToolPages

extension AppletPage {
  /// A failed build can supply diagnostics, but no scene, clipboard or console from the earlier generation.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    // Only an applet the user vouched for reaches Claude as page text or pictures; any other may be written by someone else.
    guard runtime.trust.isVouched(loaded.folder) else { throw ToolFailure("Claude's page tools are unavailable for applet \(loaded.id).") }

    return try await runtime.withSettled(loaded, forClaude: true) { _ in
      let generation = loaded.generation
      guard let generationScene = scene else { throw ToolFailure("The tab has closed.") }

      @MainActor func check() throws {
        try runtime.requireCurrent(loaded, generation: generation)
        guard runtime.trust.vouchedHashes(loaded.folder) == loaded.loadedHashes, generationScene == scene else {
          throw ToolFailure("The applet changed while the tool was running.")
        }
      }

      try check()
      let driver = SceneDriver(name: "Tab \(id)", heading: "\(title)  \(url.absoluteString)", console: {
        try check()
        return self.loaded.console
      }, clipboard: { action in
        try check()
        try await self.performClipboard(action, computer: true)
        try check()
      }) { action in
        try check()
        let reply = try await self.runtime.runner(for: self.loaded.folder).act(action, on: generationScene)
        try check()
        return reply
      }

      do {
        let result = try await driver.perform(tool, input)
        try check()
        return result
      } catch {
        try check()
        throw error
      }
    }
  }
}
