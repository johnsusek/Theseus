import AppKit
import ClaudeEngine
import TheseusCore
import TheseusUI

/// What the browser tools do on an extension's tab. Its view runs in the runner, out of reach of the tools that read, draw or act on
/// a view, so those refuse; read_console_messages reads what the extension logged.
extension ExtensionPage {
  /// Runs one tool, first waiting for a build an edit just started. When that build failed the tool still runs on the build before,
  /// and its reply starts with the compiler's errors.
  func run(_ tool: BrowserTools.Tool, _ input: JSONValue) async throws -> HostToolResult {
    let errors = try await loader.settle(loaded)
    var result = try perform(tool, input)

    if !errors.isEmpty { result.text = "The newest build failed, so the tab still runs the build before it:\n\(LoadedExtension.text(errors))\n\n\(result.text)" }

    return result
  }

  private func perform(_ tool: BrowserTools.Tool, _ input: JSONValue) throws -> HostToolResult {
    switch tool {
    case .readConsoleMessages:
      return HostToolResult(try consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .navigate:
      throw ToolFailure("An extension's tab has no address to load. load_extension opens an extension's tab, and tabs_create opens a web tab.")
    case .javascriptTool, .readNetworkRequests, .fileUpload:
      throw ToolFailure("\(tool.rawValue) works on web pages; this tab runs an extension, which has no page script, requests or file inputs.")
    default:
      throw ToolFailure("\(tool.rawValue) cannot reach an extension's tab yet, because its view runs in a separate sandboxed process.")
    }
  }

  private func consoleText(limit: Int, onlyErrors: Bool, pattern: String?) throws -> String {
    var lines = loaded.console

    if case .failed(_, let output) = loaded.build.result { lines.append(output) }

    if onlyErrors { lines = lines.filter { $0.range(of: "error|fatal|exception|failed", options: [.regularExpression, .caseInsensitive]) != nil } }

    if let pattern {
      let expression = try Regex(pattern).ignoresCase()

      lines = lines.filter { $0.contains(expression) }
    }

    guard !lines.isEmpty else { return onlyErrors ? "No errors in what the extension logged." : "The extension has logged nothing; it logs with theseus.log." }

    return (lines.suffix(limit) + (lines.count > limit ? ["(\(lines.count - limit) earlier lines left out; raise limit to see them)"] : [])).joined(separator: "\n")
  }
}
