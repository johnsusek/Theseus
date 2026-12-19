import AppKit
import TheseusCore

/// A link after its caller resolves its base path, place, and special destinations.
@MainActor
enum ViewerLink {
  case address(URL)
  case file(URL, place: FilePlace?)

  func open(externally: Bool, show: (ViewerTarget) -> Void, missing: (URL) -> Void) {
    switch self {
    case .address(let url):
      if externally || !["http", "https"].contains(url.scheme?.lowercased()) {
        NSWorkspace.shared.open(url)
      } else {
        show(.page(url.absoluteString))
      }
    case .file(let url, let place):
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return missing(url) }

      if externally || isDirectory.boolValue {
        NSWorkspace.shared.open(url)
      } else {
        show(.file(url, place: place))
      }
    }
  }
}
