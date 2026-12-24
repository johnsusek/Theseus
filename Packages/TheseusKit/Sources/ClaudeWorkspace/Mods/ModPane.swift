import ClaudeEngine

/// A pane a mod opened, from the roster in a `ui_panes` push.
public struct ModPane: Sendable, Hashable, Identifiable {
  public var id: String
  /// The tab title, which is the id when the roster gives none.
  public var title: String
  /// The plugin that opened the pane.
  public var plugin: String
  /// Whether Escape closes the pane.
  public var closesOnEscape: Bool
  /// A theme key, an Ink color name or a CSS color.
  public var backgroundColor: String?

  /// Makes a pane from its parts.
  public init(id: String, title: String, plugin: String, closesOnEscape: Bool = false, backgroundColor: String? = nil) {
    self.id = id
    self.title = title
    self.plugin = plugin
    self.closesOnEscape = closesOnEscape
    self.backgroundColor = backgroundColor
  }

  init?(_ json: JSONValue) {
    guard let id = json["id"]?.string else { return nil }

    self.init(id: id, title: json["title"]?.string ?? id, plugin: json["plugin"]?.string ?? "", closesOnEscape: json["close_on_escape"]?.bool == true, backgroundColor: json["background_color"]?.string)
  }
}

/// The size a pane has on screen, in the body font's character widths and line heights.
public struct ModViewport: Sendable, Hashable {
  public var columns: Int
  public var rows: Int

  /// Makes a viewport of `columns` by `rows`.
  public init(columns: Int, rows: Int) {
    self.columns = columns
    self.rows = rows
  }

  var json: JSONValue { ["columns": .number(Double(columns)), "rows": .number(Double(rows)), "isFullscreen": true] }
}

/// What a pane shows: the tree its mod drew, nothing while no hook draws it, or why the render failed.
public enum ModDrawing: Sendable, Hashable {
  /// The tree the mod drew.
  case tree(ModNode)
  /// No hook drew the pane.
  case empty
  /// The render failed, with the error's description.
  case failed(String)
}
