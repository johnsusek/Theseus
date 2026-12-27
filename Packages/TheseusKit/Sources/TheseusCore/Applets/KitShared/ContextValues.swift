import Foundation

// TheseusCore and the applet kit both compile this file, so Theseus and the runner read a context's requests as the same types;
// the kit shows its host parts only to its host.

/// What a context asks of Theseus on behalf of a view in one window.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum ContextRequest: Codable, Sendable {
  /// Adds text to the shown conversation's prompt without sending it.
  case insertIntoPrompt(String)
  /// Starts a turn with text in the conversations that watch the applet.
  case sendToClaude(String)
  /// Shows an http or https page in the Viewer.
  case open(URL)
  /// Opens the applet's own Viewer tab with this mount id.
  case openTab(String)
  /// Asks Claude a short question with no tools; needs ``AppletCapability/ask``.
  case ask(String)
  /// Puts text on the clipboard.
  case copy(String)
  /// Shows an open panel for files of these uniform types, any when empty.
  case pickFiles(types: [String], multiple: Bool)
}

