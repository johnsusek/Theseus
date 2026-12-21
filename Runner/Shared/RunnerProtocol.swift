import Foundation
@_spi(Host) import TheseusExtensionKit

/// What Theseus asks of its extension runner over the connection to the runner's process: an encoded `RunnerCall`, answered with
/// data, why it failed, or both, or an encoded `RunnerPost`, which takes no answer.
@objc(ExtensionRunnerProtocol)
protocol ExtensionRunnerProtocol {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
  func post(_ call: Data)
}

/// What the runner tells Theseus over the same connection: an encoded `HostCall`, answered the same way, or an encoded `HostPost`.
@objc(ExtensionRunnerHostProtocol)
protocol ExtensionRunnerHostProtocol {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
  func post(_ call: Data)
}

/// A call in either direction travels as a binary property list, which keeps the data files it carries as raw bytes.
protocol RunnerMessage: Codable, Sendable {}

extension RunnerMessage {
  init(message: Data) throws { self = try PropertyListDecoder().decode(Self.self, from: message) }

  func message() throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(self)
  }
}

/// What Theseus asks of a runner and waits for.
enum RunnerCall: RunnerMessage {
  /// Establishes the XPC transport without sharing artifact data, answered with empty data.
  case probe
  /// Replied to with a JSON `RunnerContents`.
  case load(RunnerLoad)
  /// What the artifact's kit found in the collections its views read, replied to with a JSON ArtifactLoadReport.
  case loadReport(artifact: String)
  /// Runs one of Claude's tools on a scene, replied to with a JSON `RunnerAnswer`.
  case act(scene: String, action: RunnerAction)
}

/// What Theseus tells a runner without waiting.
enum RunnerPost: RunnerMessage {
  /// Hands a native artifact the data files that changed on disk since its snapshot, an encoded RunnerFileChanges.
  case setFileChanges(artifact: String, changes: Data)
  /// The project, conversations and shown conversation of a window, an encoded WindowSnapshot, or nil once the window closed.
  case setWindow(id: String, snapshot: Data?)
  /// Replaces the capabilities of an artifact the runner already loaded, as when the user approves a changed manifest.
  case setCapabilities(artifact: String, capabilities: [ArtifactCapability])
}

/// Loads a build of `artifact`, the artifact's id, and makes its `Main()`, with the capabilities it was granted. `drafts` are the
/// unsaved edits the artifact's previous process handed back, which a fresh process takes on its first load.
struct RunnerLoad: Codable, Sendable {
  var artifact: String
  var dylib: String
  var symbol: String
  var generation: Int
  var capabilities: [ArtifactCapability]
  var wipe: Bool
  var files: Data
  var drafts: Data?
}

/// What the runner asks of Theseus and waits for. Each runner holds one artifact, and Theseus knows which, so no call names an
/// artifact.
enum HostCall: RunnerMessage {
  /// The artifact set one of its data files; Theseus checks the name, the size and the JSON before writing it. Replied to with an
  /// encoded RunnerFileChanges holding the file as it is now, and why the write failed.
  case write(name: String, data: Data, expected: Data?)
  /// The artifact removed one of its records, which still held `expected`. Replied to as `write` is.
  case remove(name: String, expected: Data?)
  /// A context's call on behalf of a view in `window`: an encoded ContextRequest, answered with JSON.
  case request(window: String, request: Data)
}

/// What the runner tells Theseus without waiting.
enum HostPost: RunnerMessage {
  case log(String)
  /// The artifact's unsaved edits, an encoded `[String: ExtensionData.Draft]`, or empty data once none are left. Theseus keeps them
  /// for the artifact's next process.
  case keepDrafts(Data)
}

/// Data files as they are now. A nil `data` is a file that is gone, and one that failed to read carries the last bytes read.
struct RunnerFileChanges: Codable, Sendable {
  struct File: Codable, Sendable {
    var name: String
    var data: Data?
    var failure: String?
  }

  var revision: Int
  var files: [File]
  var listingFailure: String?
}

struct RunnerFiles: Codable, Sendable {
  var revision: Int
  var files: [String: Data]
  var failures: [String: String]
  var listingFailure: String?
}

/// What a loaded build declares, read from its `Main()` in the runner.
struct RunnerContents: Codable, Equatable, Sendable {
  static let replyLimit = 256 << 10
  static let clipboardLimit = 64 << 10
  static let maxMounts = 64

  var isValid: Bool {
    Self.valid(tabs, allowsDefault: true) && Self.valid(lists, allowsDefault: false) && Self.valid(windows, allowsDefault: true) && (image == nil || image.flatMap(UUID.init(uuidString:)) != nil)
  }

  private static func valid(_ items: [Item], allowsDefault: Bool) -> Bool {
    guard items.count <= maxMounts, Set(items.map(\.id)).count == items.count else { return false }

    return items.enumerated().allSatisfy { index, item in
      (!item.id.isEmpty || (allowsDefault && index == 0))
        && valid(item.id, bytes: 128) && valid(item.title, bytes: 512) && valid(item.systemImage, bytes: 128)
    }
  }

  private static func valid(_ value: String, bytes: Int) -> Bool {
    value.utf8.count <= bytes && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  /// A Viewer tab, sidebar list or app window. A window has no symbol.
  struct Item: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var systemImage: String
  }

  var tabs: [Item]
  var lists: [Item]
  /// The `AppWindow`s, which only an app's shell opens.
  var windows: [Item]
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
  case scrollArea(ref: Int, deltaX: Double, deltaY: Double)
  case picture
  /// Reads the focused selection and checks editability for Cut.
  case copySelection(cut: Bool)
  case deleteSelection(matching: String)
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

/// The runner's scene for one Viewer tab or sidebar list. Its id carries the artifact's id, surface, item, window and page, so the runner
/// shows the right view, with that window's context, with no message.
struct RunnerScene: Equatable, Sendable {
  enum Surface: String, Sendable { case tab, list, window }

  var artifact: String
  var surface: Surface
  /// The tab's or list's id.
  var item: String
  var window: String
  var page: String

  init(artifact: String, surface: Surface, item: String, window: String, page: String) {
    self.artifact = artifact
    self.surface = surface
    self.item = item
    self.window = window
    self.page = page
  }

  /// Nil for an id that is no runner scene's, which is an expected miss.
  init?(id: String) {
    let parts: [String]

    do {
      parts = try JSONDecoder().decode([String].self, from: Data(id.utf8))
    } catch {
      return nil
    }

    guard parts.count == 5, let surface = Surface(rawValue: parts[1]) else { return nil }

    artifact = parts[0]
    self.surface = surface
    item = parts[2]
    window = parts[3]
    page = parts[4]
  }

  /// Artifact, surface, item, window and page as a JSON array, which encoding strings cannot fail to make.
  var id: String {
    let quoted = [artifact, surface.rawValue, item, window, page].map { part in "\"" + part.unicodeScalars.map { $0 == "\"" || $0 == "\\" || $0.value < 0x20 ? String(format: "\\u%04x", $0.value) : String($0) }.joined() + "\"" }

    return "[\(quoted.joined(separator: ","))]"
  }
}
