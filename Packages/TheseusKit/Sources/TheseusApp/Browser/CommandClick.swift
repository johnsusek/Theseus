import AppKit
import WebKit

extension WKNavigationAction {
  /// Opens a Command-clicked web link in the user's browser and returns true. Only web addresses leave, so a page cannot open an app
  /// or a custom scheme through a click its script made.
  @MainActor func opensInBrowser() -> Bool {
    guard navigationType == .linkActivated, modifierFlags.contains(.command), let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }

    NSWorkspace.shared.open(url)
    return true
  }
}
