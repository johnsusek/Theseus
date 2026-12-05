import Foundation

/// What a conversation's Viewer keeps across launches: what the user opened, for the start page, and the open tabs.
struct ViewerState: Codable, Equatable {
  var opened: [ViewerEntry] = []
  /// The open tabs in order, the start page's by its id alone.
  var tabs: [ViewerEntry] = []
  var pinned: [String] = []
  var preview: String?
  var selection: String?
}

/// Each conversation's Viewer state, by session id, in a file beside the workspace's records.
@MainActor
final class ViewerStore {
  private let file: URL
  private var states: [String: ViewerState] = [:]

  init(file: URL) {
    self.file = file
    guard FileManager.default.fileExists(atPath: file.path) else { return }

    do {
      states = try JSONDecoder().decode([String: ViewerState].self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read the Viewer's tabs at \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  subscript(session: String) -> ViewerState? {
    get { states[session] }
    set {
      guard newValue != states[session] else { return }

      states[session] = newValue
      save()
    }
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(states).write(to: file, options: .atomic)
    } catch {
      log.error("Could not save the Viewer's tabs to \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
