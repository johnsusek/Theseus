import ClaudeEngine
import TheseusCore
import ToolPages

extension AppletPage {
  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// which the user cannot see under the errors, and its reply starts with the compiler's errors and says so.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    // Only an applet the user vouched for reaches Claude as page text or pictures; any other may be written by someone else.
    guard runtime.trust.isVouched(loaded.folder) else { throw ToolFailure("Claude's page tools are unavailable for applet \(loaded.id).") }

    let driver = SceneDriver(name: "Tab \(id)", heading: "\(title)  \(url.absoluteString)", console: { [loaded] in
      if case .failed(_, let output) = loaded.build.result { return loaded.console + [output] }

      return loaded.console
    }, clipboard: { [weak self] action in
      guard let self else { throw ToolFailure("The tab has closed.") }

      try await performClipboard(action, computer: true)
    }) { [weak self] action in
      guard let self, let scene else { throw ToolFailure("Tab \(self?.id ?? "") is not running; read_console_messages says why.") }

      return try await runtime.runner(for: loaded.folder).act(action, on: scene)
    }

    return try await runtime.withSettled(loaded) { errors in
      var result = try await driver.perform(tool, input)

      if !errors.isEmpty { result.text = "The newest build failed, and the user sees these errors in place of the view:\n\(errors.toolText)\n\nThe build before it still runs under them, and this is from it:\n\(result.text)" }

      return result
    }
  }
}
