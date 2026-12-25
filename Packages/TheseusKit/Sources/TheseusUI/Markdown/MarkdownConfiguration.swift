import AppKit
import MarkdownEngine
import MarkdownEngineCodeBlocks
import TheseusCore

extension MarkdownEditorConfiguration {
  /// The Markdown both editors share, the Viewer's and the prompt's: GitHub's extensions, highlighted code and the transcript's spacing.
  static let theseus = {
    var configuration = MarkdownEditorConfiguration.default
    configuration.services.syntaxHighlighter = HighlightJSBridge()
    configuration.extensions = [HTMLExtension(), StrikethroughExtension(), AlertExtension(), FootnoteExtension(), EmojiExtension(aliases: emojiAliases)]
    configuration.paragraph = ParagraphStyle(spacingFactor: 0.25, lineHeightExtraSpacing: 4, blankLineHeight: 10)
    configuration.headings.topSpacingEm = [0, 1, 0.8, 0.65, 0.5, 0.4]
    configuration.headings.bottomSpacing = 0
    configuration.lists.extraLineHeight = 4
    configuration.lists.indentPerLevel = 16
    configuration.lists.bulletScale = 1.4
    configuration.table = TableStyle(cellInsets: TextInsets(horizontal: 12, vertical: 8.5), topSpacing: 0, fillsWidth: true)
    return configuration
  }()

  /// GitHub's emoji shortcodes, from gemoji.
  private static let emojiAliases: [String: String] = {
    do {
      guard let url = Bundle.module.url(forResource: "GitHubEmoji", withExtension: "json") else { throw CocoaError(.fileNoSuchFile) }

      return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    } catch {
      log.error("Emoji shortcodes failed to load: \(error, privacy: .public)")
      return [:]
    }
  }()
}
