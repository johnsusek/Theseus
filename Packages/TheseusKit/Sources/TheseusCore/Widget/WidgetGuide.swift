/// The guide `read_me` returns: its opening part, then its `## Module: <name>` sections by name.
public struct WidgetGuide {
  /// The module names `read_me` accepts.
  public static let moduleNames = ["diagram", "mockup", "interactive", "data_viz", "chart", "art", "elicitation"]
  /// The text before the first module section, trimmed.
  public let core: String
  /// Each module's section by name, starting with its `## Module:` heading.
  public let modules: [String: String]

  /// Splits the whole guide text into its opening part and module sections.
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
