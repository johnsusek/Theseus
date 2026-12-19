import Foundation

/// What Theseus asks of its extension runner over the connection to the runner's process.
@objc(ExtensionRunnerProtocol)
protocol ExtensionRunnerProtocol {
  /// Loads a build of the artifact in `folder` and makes its `Main()`, with the capabilities it was granted. Replies with a JSON
  /// `RunnerContents`, or why it failed.
  func load(folder: String, dylib: String, symbol: String, generation: Int, capabilities: [String], wipe: Bool, files: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// Hands a native artifact its data files, an encoded RunnerFiles snapshot, whenever one changes on disk.
  func setFiles(folder: String, files: Data)
  /// The project, conversations and shown conversation of a window, an encoded WindowSnapshot, or nil once the window closed.
  func setWindow(id: String, snapshot: Data?)
  /// Replaces the capabilities of an artifact the runner already loaded, as when the user approves a changed manifest.
  func setCapabilities(folder: String, capabilities: [String])
  /// Runs a JSON `RunnerAction` of Claude's tools on a scene. Replies with a JSON `RunnerAnswer`, or why it failed.
  func act(scene: String, action: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// What the runner tells Theseus over the same connection. Each runner holds one artifact, and Theseus knows which, so no call names
/// a folder.
@objc(ExtensionRunnerHostProtocol)
protocol ExtensionRunnerHostProtocol {
  func log(line: String)
  /// The artifact set one of its data files; Theseus checks the name, the size and the JSON before writing it.
  func write(name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// A context's call on behalf of a view in `window`: an encoded ContextRequest, answered with JSON or why it failed.
  func request(window: String, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// A runner process runs one artifact for its whole life. Asked to load another, it replies with this failure and exits, and Theseus
/// starts a new process, since ExtensionKit can hand back a process Theseus already let go of.
let runnerHoldsAnotherArtifact = "The runner already runs another artifact."

struct RunnerFileChange: Codable, Sendable {
  var revision: Int
  var name: String
  var data: Data?
  var failure: String?
}

struct RunnerFiles: Codable, Sendable {
  var revision: Int
  var files: [String: Data]
  var failures: [String: String]
  var listingFailure: String?
}

/// What a loaded build declares, read from its `Main()` in the runner.
struct RunnerContents: Codable, Equatable, Sendable {
  /// A Viewer tab or sidebar list.
  struct Item: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var systemImage: String
  }

  var tabs: [Item]
  var lists: [Item]
  /// The Mach-O UUID of the build's image, which crash reports name images by.
  var image: String?
}

/// What Claude's tools do to a scene inside the runner, which owns its views. Points are the scene's, from its top left corner.
enum RunnerAction: Codable, Sendable {
  case read
  /// Presses an element, or picks the item of an open menu.
  case press(ref: Int)
  /// Sets a switch, slider, field or pop-up button to a value written as text.
  case setValue(ref: Int, value: String)
  case click(x: Double, y: Double, clicks: Int, isRight: Bool, modifiers: UInt)
  case drag(fromX: Double, fromY: Double, toX: Double, toY: Double)
  case keys([RunnerKey])
  case scroll(x: Double, y: Double, deltaX: Double, deltaY: Double)
  case picture
  /// The focused text field's selection, removed from the field with `cut`, for Theseus to put on the clipboard.
  case copySelection(cut: Bool)
  /// Text from Theseus's clipboard typed over the focused text field's selection.
  case insert(String)
}

struct RunnerKey: Codable, Sendable {
  var code: UInt16
  var characters: String
  var modifiers: UInt
}

/// One accessibility element of a scene, or one item of a menu open over it, in reading order.
struct RunnerElement: Codable, Equatable, Sendable {
  var ref: Int
  var depth: Int
  /// The role without its AX prefix, such as Button or Slider.
  var role: String
  var label: String
  var value: String
  var x: Double
  var y: Double
  var width: Double
  var height: Double
  var isEnabled: Bool
  var isFocused: Bool
  /// In a sheet, popover or open menu, which the host shows apart from the tab, so the element has no place in it and is pressed.
  var isFloating: Bool
}

struct RunnerAnswer: Codable, Sendable {
  var elements: [RunnerElement] = []
  /// What a pressed or set element holds afterwards.
  var value: String?
  /// The scene drawn as a PNG, `scale` pixels per point, and its size in points.
  var png: Data?
  var scale: Double = 1
  var width: Double = 0
  var height: Double = 0
}

/// The runner's scene for one Viewer tab or sidebar list. Its id carries the folder, surface, item and window, so the runner shows the
/// right view, with that window's context, with no message.
struct RunnerScene: Equatable, Sendable {
  enum Surface: String, Sendable { case tab, list }

  var folder: String
  var surface: Surface
  /// The tab's or list's id.
  var item: String
  var window: String

  init(folder: String, surface: Surface, item: String, window: String) {
    self.folder = folder
    self.surface = surface
    self.item = item
    self.window = window
  }

  /// Nil for an id that is no runner scene's, which is an expected miss.
  init?(id: String) {
    let parts: [String]

    do {
      parts = try JSONDecoder().decode([String].self, from: Data(id.utf8))
    } catch {
      return nil
    }

    guard parts.count == 4, let surface = Surface(rawValue: parts[1]) else { return nil }

    folder = parts[0]
    self.surface = surface
    item = parts[2]
    window = parts[3]
  }

  /// Folder, surface, item and window as a JSON array, which encoding strings cannot fail to make.
  var id: String {
    let quoted = [folder, surface.rawValue, item, window].map { part in "\"" + part.unicodeScalars.map { $0 == "\"" || $0 == "\\" || $0.value < 0x20 ? String(format: "\\u%04x", $0.value) : String($0) }.joined() + "\"" }

    return "[\(quoted.joined(separator: ","))]"
  }
}
