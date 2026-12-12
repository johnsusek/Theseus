/// The guide `read_me` returns: its opening part, then its `## Module: <name>` sections by name.
public struct WidgetGuide {
  public static let moduleNames = ["diagram", "mockup", "interactive", "data_viz", "chart", "art", "elicitation"]
  public let core: String
  public let modules: [String: String]

  public init(_ text: String) {
    let parts = text.components(separatedBy: "\n## Module: ")
    var modules: [String: String] = [:]

    for part in parts.dropFirst() {
      modules[String(part.prefix { !$0.isNewline })] = "## Module: " + part.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    core = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
    self.modules = modules
  }
}
