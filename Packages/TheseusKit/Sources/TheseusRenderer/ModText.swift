import AppKit

/// Markdown and code for a mod's pane, styled as the transcript styles them.
@MainActor
public enum ModText {
  /// Markdown `source` as paragraphs in `font` and `color`, with no newline after the last.
  public static func markdown(_ source: String, font: NSFont, color: NSColor) -> NSAttributedString {
    Markdown.paragraphs(source, style: MarkdownStyle(font: font, color: color, lineSpacing: 2)).joined(terminated: false)
  }

  /// Code `source` in `font`, colored as `language`.
  ///
  /// `language` is a highlight.js name or alias; without one it knows, the code is plain.
  public static func code(_ source: String, language: String?, font: NSFont) -> NSAttributedString {
    let lines = CodeHighlighter.lines(source.components(separatedBy: "\n"), language: language, font: font, color: .labelColor)
    let result = NSMutableAttributedString()

    for (index, line) in lines.enumerated() {
      if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: font])) }

      result.append(line)
    }

    return result
  }
}
