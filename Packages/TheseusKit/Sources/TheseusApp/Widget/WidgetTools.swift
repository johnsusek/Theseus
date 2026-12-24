import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusCore
import ToolPages

/// The `visualize` server, named as the desktop app names its own, so skills written for that app find `show_widget` and `read_me`
/// here and the transcript draws the widget in place of the call's row.
@MainActor
enum WidgetTools {
  static let serverName = "visualize"

  private static let guide: WidgetGuide? = {
    guard let url = Bundle.module.url(forResource: "widget-guide", withExtension: "md") else { return nil }

    do {
      return try WidgetGuide(String(contentsOf: url, encoding: .utf8))
    } catch {
      log.error("Could not read widget-guide.md: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }()

  static func server(for session: Session) -> HostServer {
    let modules: [String: JSONValue] = ["modules": ["type": "array", "items": ["type": "string", "enum": .array(WidgetGuide.moduleNames.map(JSONValue.string))], "description": "The modules whose guidance to add; pick all that fit."]]
    let widget: [String: JSONValue] = [
      "title": ["type": "string", "description": "A short snake_case name that tells this widget apart from others in the conversation, such as q4_revenue_by_region."],
      "widget_code": ["type": "string", "description": "SVG starting with <svg, or an HTML fragment without DOCTYPE, html, head or body tags, colored with the guide's CSS variables."]
    ]

    return HostServer(name: serverName, tools: [
      hostTool("read_me", "Returns the guide show_widget follows, with the CSS variables, SVG classes and host functions, plus the modules named; call it silently once before the first show_widget.", modules, optional: ["modules"], for: session) { call, _ in
        guard let guide else { throw ToolFailure("widget-guide.md is missing from Theseus.app.") }

        let names = call.arguments["modules"]?.array?.compactMap(\.string) ?? []
        let unknown = names.filter { guide.modules[$0] == nil }
        guard unknown.isEmpty else { throw ToolFailure("No module named \(unknown.joined(separator: ", ")). Modules: \(WidgetGuide.moduleNames.joined(separator: ", ")).") }

        return HostToolResult(([guide.core] + names.compactMap { guide.modules[$0] }).joined(separator: "\n\n"))
      },
      hostTool("show_widget", "Draws SVG or an HTML fragment inline in the transcript, where a click handler can call sendPrompt(text) to send text as the user's next message.", widget, for: session) { call, _ in
        guard !(try call.string("widget_code")).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("widget_code is empty.") }

        return "Shown to the user in the transcript. Don't repeat its content in text."
      }
    ])
  }
}
