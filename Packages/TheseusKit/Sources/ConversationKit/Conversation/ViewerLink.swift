import AppKit
import TheseusCore

/// A link after its caller resolves its base path, place, and special destinations.
@MainActor
package enum ViewerLink {
  case address(URL)
  case file(URL, place: FilePlace?)

  package func open(externally: Bool, show: (ViewerTarget) -> Void, missing: (URL) -> Void) {
    switch self {
    case .address(let url):
      let scheme = url.scheme?.lowercased() ?? ""
      guard externalLinkSchemes.contains(scheme) else { return NSSound.beep() }

      if externally || scheme == "mailto" {
        NSWorkspace.shared.open(url)
      } else {
        show(.page(url.absoluteString))
      }
    case .file(let url, let place):
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return missing(url) }

      // Revealed rather than opened, because opening a package such as an app launches it.
      if isDirectory.boolValue {
        // The Viewer passes on a folder Finder may not show to the files sidebar.
        guard canReveal(url) else { return show(.file(url, place: nil)) }

        NSWorkspace.shared.activateFileViewerSelecting([url])
      } else if externally {
        NSWorkspace.shared.open(url)
      } else {
        show(.file(url, place: place))
      }
    }
  }
}
