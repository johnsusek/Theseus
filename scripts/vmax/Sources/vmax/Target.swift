import AppKit

/// Finds the app a command acts on and the element a path names in it.
enum Target {
  static func app(_ name: String?) throws -> NSRunningApplication {
    let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }

    guard let name else {
      guard let front = NSWorkspace.shared.frontmostApplication else { throw Failure("no app is frontmost") }
      return front
    }

    let match = running.first { $0.localizedName == name || $0.bundleIdentifier == name } ?? running.first { $0.localizedName?.localizedCaseInsensitiveContains(name) == true }
    guard let match else { throw Failure("no running app named \(name)") }

    return match
  }

  static func root(of app: NSRunningApplication) -> Element { Element(ref: AXUIElementCreateApplication(app.processIdentifier)) }

  /// A path is child indices from the app element joined by slashes, such as 0/2/5, as `tree` prints them.
  static func element(at path: String, in app: NSRunningApplication) throws -> Element {
    var current = root(of: app)

    for step in path.split(separator: "/") {
      guard let index = Int(step) else { throw Failure("\(path) is not a path of child indices") }

      let children = current.children
      guard children.indices.contains(index) else { throw Failure("\(path) has no child \(index); run tree again, the UI changed") }

      current = children[index]
    }

    return current
  }
}
