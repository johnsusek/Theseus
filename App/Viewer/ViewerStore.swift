import Foundation

/// What a conversation's Viewer keeps across launches: what the user opened, for the start page, and the open tabs apart from the
/// pinned ones, which every Viewer shares.
struct ViewerState: Codable, Equatable {
  var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  var tabs: [ViewerEntry] = []
  var preview: String?
  var selection: String?
}

/// Each conversation's Viewer state, by session id, and the pinned tabs every Viewer shows, in files beside the workspace's records.
@MainActor
final class ViewerStore {
  /// Posted when the pinned tabs change, for every Viewer to show them.
  static let pinsChanged = Notification.Name("ViewerPinsChanged")
  private let file: URL
  private let pinsFile: URL
  private var states: [String: ViewerState] = [:]
  /// The pinned tabs in order, in every project's Viewers.
  var pinned: [ViewerEntry] = [] {
    didSet {
      guard pinned != oldValue else { return }

      write(pinned, to: pinsFile)
      NotificationCenter.default.post(name: Self.pinsChanged, object: self)
    }
  }

  init(directory: URL) {
    file = directory.appending(path: "viewer-tabs.json")
    pinsFile = directory.appending(path: "viewer-pins.json")
    states = read(file) ?? [:]
    pinned = read(pinsFile) ?? []
  }

  private func read<Value: Decodable>(_ url: URL) -> Value? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }

    do {
      return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    } catch {
      log.error("Could not read the Viewer's tabs at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  subscript(session: String) -> ViewerState? {
    get { states[session] }
    set {
      guard newValue != states[session] else { return }

      states[session] = newValue
      write(states, to: file)
    }
  }

  private func write(_ value: some Encodable, to url: URL) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(value).write(to: url, options: .atomic)
    } catch {
      log.error("Could not save the Viewer's tabs to \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
