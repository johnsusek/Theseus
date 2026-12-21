import AppKit

/// Replaces what the general pasteboard holds with `text`.
@MainActor
package func copyToPasteboard(_ text: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(text, forType: .string)
}
