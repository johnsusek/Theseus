import AppKit

// Prints and acts on the accessibility elements of apps in this Mac's GUI session. Run over SSH in a test VM, where the
// Accessibility permission belongs to sshd-keygen-wrapper.

let usage = """
  usage: vmax apps
         vmax tree [--app NAME] [--depth N]   elements with their paths, frames in points and actions
         vmax press PATH [--app NAME]          AXPress
         vmax action PATH NAME [--app NAME]    any action the element lists, such as ShowMenu or Raise
         vmax set PATH TEXT [--app NAME]       set the element's value
         vmax focus PATH [--app NAME]          give the element keyboard focus
         vmax select PATH [--app NAME]         select a row, tab or other selectable element
  NAME is an app name or bundle id; the frontmost app when left out.
  """

var arguments = Array(CommandLine.arguments.dropFirst())

@MainActor func option(_ name: String) -> String? {
  guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }

  let value = arguments[index + 1]
  arguments.removeSubrange(index...index + 1)
  return value
}

func printTree(_ element: Element, path: [Int], depth: Int, limit: Int) {
  let indent = String(repeating: "  ", count: path.count)
  print("\(indent)\(path.map(String.init).joined(separator: "/")) \(element.summary)")
  guard depth < limit else { return }

  // Collapsed rows and hidden views report a zero size; their subtrees are not on screen.
  for (index, child) in element.children.enumerated() where child.frame.map({ $0.width > 0 && $0.height > 0 }) ?? true {
    printTree(child, path: path + [index], depth: depth + 1, limit: limit)
  }
}

@MainActor func run() throws {
  let appName = option("--app")
  let depth = option("--depth").flatMap(Int.init) ?? 30
  guard let command = arguments.first else { throw Failure(usage) }

  guard AXIsProcessTrusted() else { throw Failure("this process has no Accessibility permission; grant it to the program that launched vmax") }

  switch command {
  case "apps":
    let front = NSWorkspace.shared.frontmostApplication

    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
      print("\(app.processIdentifier) \(app.localizedName ?? "?") \(app.bundleIdentifier ?? "")\(app == front ? " (frontmost)" : "")")
    }
  case "tree":
    let app = try Target.app(appName)
    let mode = CGDisplayCopyDisplayMode(CGMainDisplayID())
    let scale = mode.map { Double($0.pixelWidth) / Double($0.width) } ?? 1

    print("\(app.localizedName ?? "?") pid \(app.processIdentifier); frames in points, \(scale) pixels per point")
    for (index, child) in Target.root(of: app).children.enumerated() {
      printTree(child, path: [index], depth: 1, limit: depth)
    }
  case "press", "action", "set", "focus", "select":
    guard arguments.count >= 2 else { throw Failure(usage) }

    let app = try Target.app(appName)
    let element = try Target.element(at: arguments[1], in: app)
    // Printed before acting, since a press that closes a dialog leaves nothing to describe.
    print(element.summary)

    switch command {
    case "press": try element.perform(kAXPressAction)
    case "focus": try element.set(kAXFocusedAttribute, to: kCFBooleanTrue)
    case "select": try element.set(kAXSelectedAttribute, to: kCFBooleanTrue)
    case "action":
      guard arguments.count >= 3 else { throw Failure(usage) }
      let name = arguments[2]
      try element.perform(name.hasPrefix("AX") ? name : "AX" + name)
    default:
      guard arguments.count >= 3 else { throw Failure(usage) }
      try element.set(kAXValueAttribute, to: arguments[2] as CFString)
    }
  default:
    throw Failure(usage)
  }
}

do {
  try run()
} catch let failure as Failure {
  FileHandle.standardError.write(Data((failure.message + "\n").utf8))
  exit(1)
} catch {
  FileHandle.standardError.write(Data("\(error)\n".utf8))
  exit(1)
}
