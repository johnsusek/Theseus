import Foundation
// The runners and applet shells compile this folder too, and read the capability and request types from the kit, which compiles the same
// declarations TheseusCore does.
#if !SWIFT_PACKAGE
@_spi(Host) import TheseusAppletKit
#endif

/// What an applet's host asks of the process that runs it over the connection between them: an encoded `RunnerCall`, answered with data,
/// why it failed, or both, or an encoded `RunnerPost`, which takes no answer. The host is Theseus for a runner of its pool and the agent for
/// an applet in the Dock.
@objc(AppletRunnerProtocol)
package protocol AppletRunnerProtocol {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
  func post(_ call: Data)
}

/// What the process tells its host over the same connection: an encoded `HostCall`, answered the same way, or an encoded `HostPost`.
@objc(AppletRunnerHostProtocol)
package protocol AppletRunnerHostProtocol {
  func send(_ call: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
  func post(_ call: Data)
}

/// A call in either direction travels as a binary property list, which keeps the data files it carries as raw bytes.
package protocol RunnerMessage: Codable, Sendable {}

extension RunnerMessage {
  package init(message: Data) throws { self = try PropertyListDecoder().decode(Self.self, from: message) }

  package func message() throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(self)
  }
}

/// What a host asks of a runner and waits for.
package enum RunnerCall: RunnerMessage {
  /// Establishes the XPC transport without sharing applet data, answered with empty data.
  case probe
  /// Replied to with a JSON `RunnerContents`.
  case load(RunnerLoad)
  /// What the applet's kit found in the collections its views read, replied to with a JSON AppletLoadReport.
  case loadReport(applet: String)
  /// Runs one of Claude's tools on a scene, replied to with a JSON `RunnerAnswer`.
  case act(scene: String, action: RunnerAction)
}

/// What a host tells a runner without waiting.
package enum RunnerPost: RunnerMessage {
  /// Hands an applet the data files that changed on disk since its snapshot, an encoded RunnerFileChanges.
  case setFileChanges(applet: String, changes: Data)
  /// A window closed, so the applets' contexts in it end their tasks.
  case closeWindow(id: String)
  /// Replaces the capabilities of an applet the runner already loaded, as when the user approves a changed manifest.
  case setCapabilities(applet: String, capabilities: [AppletCapability])
}

/// Loads a build of `applet`, the applet's id, and makes its `Main()`, with the capabilities it was granted. `drafts` are the
/// unsaved edits the applet's previous process handed back, which a fresh process takes on its first load.
package struct RunnerLoad: Codable, Sendable {
  package var applet: String
  package var dylib: String
  package var symbol: String
  package var generation: Int
  package var capabilities: [AppletCapability]
  package var wipe: Bool
  package var files: Data
  package var drafts: Data?

  package init(applet: String, dylib: String, symbol: String, generation: Int, capabilities: [AppletCapability], wipe: Bool, files: Data, drafts: Data? = nil) {
    self.applet = applet
    self.dylib = dylib
    self.symbol = symbol
    self.generation = generation
    self.capabilities = capabilities
    self.wipe = wipe
    self.files = files
    self.drafts = drafts
  }
}

/// What the runner asks of its host and waits for. Each runner holds one applet, and the host knows which, so no call names an
/// applet.
package enum HostCall: RunnerMessage {
  /// The applet set one of its data files; the host checks the name, the size and the JSON before writing it. Replied to with an
  /// encoded RunnerFileChanges holding the file as it is now, and why the write failed.
  case write(name: String, data: Data, expected: Data?)
  /// The applet removed one of its records, which still held `expected`. Replied to as `write` is.
  case remove(name: String, expected: Data?)
  /// A context's call on behalf of a view in `window`: an encoded ContextRequest, answered with JSON.
  case request(window: String, request: Data)
}

/// What the runner tells its host without waiting.
package enum HostPost: RunnerMessage {
  case log(String)
  /// The applet's unsaved edits, an encoded `[String: AppletData.Draft]`, or empty data once none are left. The host keeps them
  /// for the applet's next process.
  case keepDrafts(Data)
}

/// Data files as they are now. A nil `data` is a file that is gone, and one that failed to read carries the last bytes read.
package struct RunnerFileChanges: Codable, Sendable {
  package struct File: Codable, Sendable {
    package var name: String
    package var data: Data?
    package var failure: String?

    package init(name: String, data: Data?, failure: String?) {
      self.name = name
      self.data = data
      self.failure = failure
    }
  }

  package var revision: Int
  package var files: [File]
  package var listingFailure: String?

  package init(revision: Int, files: [File], listingFailure: String?) {
    self.revision = revision
    self.files = files
    self.listingFailure = listingFailure
  }
}

package struct RunnerFiles: Codable, Sendable {
  package var revision: Int
  package var files: [String: Data]
  package var failures: [String: String]
  package var listingFailure: String?

  package init(revision: Int, files: [String: Data], failures: [String: String], listingFailure: String?) {
    self.revision = revision
    self.files = files
    self.failures = failures
    self.listingFailure = listingFailure
  }
}

/// What a loaded build declares, read from its `Main()` in the runner.
package struct RunnerContents: Codable, Equatable, Sendable {
  package static let replyLimit = 256 << 10
  package static let clipboardLimit = 64 << 10
  package static let maxMounts = 64

  package var isValid: Bool {
    Self.valid(tabs, allowsDefault: true) && Self.valid(lists, allowsDefault: false) && Self.valid(windows, allowsDefault: true)
  }

  private static func valid(_ items: [Mount], allowsDefault: Bool) -> Bool {
    guard items.count <= maxMounts, Set(items.map(\.id)).count == items.count else { return false }

    return items.enumerated().allSatisfy { index, item in
      (!item.id.isEmpty || (allowsDefault && index == 0))
        && valid(item.id, bytes: 128) && valid(item.title, bytes: 512) && valid(item.systemImage, bytes: 128)
    }
  }

  private static func valid(_ value: String, bytes: Int) -> Bool {
    value.utf8.count <= bytes && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  package var tabs: [Mount]
  package var lists: [Mount]
  /// The `AppletWindow`s, which only an applet's shell opens.
  package var windows: [Mount]

  package init(tabs: [Mount], lists: [Mount], windows: [Mount]) {
    self.tabs = tabs
    self.lists = lists
    self.windows = windows
  }
}

/// What Claude's tools do to a scene inside the runner, which owns its views. Points are the scene's, from its top left corner.
package enum RunnerAction: Codable, Sendable {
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
  /// Text from the host's clipboard typed over the focused text field's selection.
  case insert(String)
}

package struct RunnerKey: Codable, Sendable {
  package var code: UInt16
  package var characters: String
  package var modifiers: UInt

  package init(code: UInt16, characters: String, modifiers: UInt) {
    self.code = code
    self.characters = characters
    self.modifiers = modifiers
  }
}

/// One accessibility element of a scene, or one item of a menu open over it, in reading order.
package struct RunnerElement: Codable, Equatable, Sendable {
  package var ref: Int
  package var depth: Int
  /// The role without its AX prefix, such as Button or Slider.
  package var role: String
  package var label: String
  package var value: String
  package var x: Double
  package var y: Double
  package var width: Double
  package var height: Double
  package var isEnabled: Bool
  package var isFocused: Bool
  /// In a sheet, popover or open menu, which the host shows apart from the tab, so the element has no place in it and is pressed.
  package var isFloating: Bool

  package init(ref: Int, depth: Int, role: String, label: String, value: String, x: Double, y: Double, width: Double, height: Double, isEnabled: Bool, isFocused: Bool, isFloating: Bool) {
    self.ref = ref
    self.depth = depth
    self.role = role
    self.label = label
    self.value = value
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.isEnabled = isEnabled
    self.isFocused = isFocused
    self.isFloating = isFloating
  }
}

package struct RunnerAnswer: Codable, Sendable {
  package var elements: [RunnerElement]
  /// What a pressed or set element holds afterwards.
  package var value: String?
  /// The scene drawn as a PNG, `scale` pixels per point, and its size in points.
  package var png: Data?
  package var scale: Double
  package var width: Double
  package var height: Double

  package init(elements: [RunnerElement] = [], value: String? = nil, png: Data? = nil, scale: Double = 1, width: Double = 0, height: Double = 0) {
    self.elements = elements
    self.value = value
    self.png = png
    self.scale = scale
    self.width = width
    self.height = height
  }
}

/// The runner's scene for one Viewer tab or sidebar list. Its id carries the applet's id, surface, item, window and page, so the runner
/// shows the right view, with that window's context, with no message.
package struct RunnerScene: Equatable, Sendable {
  package enum Surface: String, Sendable { case tab, list, window }

  package var applet: String
  package var surface: Surface
  /// The tab's or list's id.
  package var item: String
  package var window: String
  package var page: String

  package init(applet: String, surface: Surface, item: String, window: String, page: String) {
    self.applet = applet
    self.surface = surface
    self.item = item
    self.window = window
    self.page = page
  }

  /// Nil for an id that is no runner scene's, which is an expected miss.
  package init?(id: String) {
    let parts: [String]

    do {
      parts = try JSONDecoder().decode([String].self, from: Data(id.utf8))
    } catch {
      return nil
    }

    guard parts.count == 5, let surface = Surface(rawValue: parts[1]) else { return nil }

    applet = parts[0]
    self.surface = surface
    item = parts[2]
    window = parts[3]
    page = parts[4]
  }

  /// Applet, surface, item, window and page as a JSON array, which encoding strings cannot fail to make.
  package var id: String {
    let quoted = [applet, surface.rawValue, item, window, page].map { part in "\"" + part.unicodeScalars.map { $0 == "\"" || $0 == "\\" || $0.value < 0x20 ? String(format: "\\u%04x", $0.value) : String($0) }.joined() + "\"" }

    return "[\(quoted.joined(separator: ","))]"
  }
}
