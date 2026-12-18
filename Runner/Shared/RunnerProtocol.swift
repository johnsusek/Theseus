import Foundation

/// What Theseus asks of its extension runner over the connection to the runner's process.
@objc(ExtensionRunnerProtocol)
protocol ExtensionRunnerProtocol {
  /// Loads a build of the extension in `folder` and makes its `Main()`. Replies with a JSON `RunnerContents`, or why it failed.
  func load(folder: String, dylib: String, symbol: String, generation: Int, files: Data?, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// Hands a native artifact its data files, an encoded RunnerFiles snapshot, whenever one changes on disk.
  func setFiles(folder: String, files: Data)
  /// The project, conversations and shown conversation of a window, an encoded WindowSnapshot, or nil once the window closed.
  func setWindow(id: String, snapshot: Data?)
  /// Cancels the tasks an extension started with `theseus.task`, as when it is turned off.
  func stopTasks(folder: String)
}

/// What the runner tells Theseus over the same connection.
@objc(ExtensionRunnerHostProtocol)
protocol ExtensionRunnerHostProtocol {
  func log(folder: String, line: String)
  /// A native artifact set one of its data files; Theseus checks the name and the JSON before writing it.
  func write(folder: String, name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void)
  /// A context's call on behalf of a view in `window`: an encoded ContextRequest, answered with JSON or why it failed.
  func request(folder: String, window: String, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
}

struct RunnerFiles: Codable, Sendable {
  var revision: Int
  var files: [String: Data]
  var failures: [String: String]
  var listingFailure: String?
}

/// What a loaded build declares, read from its `Main()` in the runner.
struct RunnerContents: Codable, Equatable, Sendable {
  struct Tab: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var systemImage: String
  }

  var name: String
  var tabs: [Tab]
  /// The Mach-O UUID of the build's image, which crash reports name images by.
  var image: String?
}

/// The runner's scene for one Viewer tab. Its id carries the folder, tab and window, so the runner shows the right view, with that
/// window's context, with no message.
struct RunnerScene: Equatable, Sendable {
  var folder: String
  var tab: String
  var window: String

  init(folder: String, tab: String, window: String) {
    self.folder = folder
    self.tab = tab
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

    guard parts.count == 3 else { return nil }

    folder = parts[0]
    tab = parts[1]
    window = parts[2]
  }

  /// Folder, tab and window as a JSON array, which encoding strings cannot fail to make.
  var id: String {
    let quoted = [folder, tab, window].map { part in "\"" + part.unicodeScalars.map { $0 == "\"" || $0 == "\\" || $0.value < 0x20 ? String(format: "\\u%04x", $0.value) : String($0) }.joined() + "\"" }

    return "[\(quoted.joined(separator: ","))]"
  }
}
