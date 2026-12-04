import Foundation

/// One per-session Viewer collection, stored beside the workspace records.
@MainActor
final class ViewerStore<Entry: Codable & Equatable> {
  private let file: URL
  private var entries: [String: [Entry]] = [:]

  init(file: URL) {
    self.file = file
    guard FileManager.default.fileExists(atPath: file.path) else { return }

    do {
      entries = try JSONDecoder().decode([String: [Entry]].self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read Viewer state at \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  subscript(session: String) -> [Entry] {
    get { entries[session] ?? [] }
    set {
      guard newValue != self[session] else { return }

      entries[session] = newValue.isEmpty ? nil : newValue
      save()
    }
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(entries).write(to: file, options: .atomic)
    } catch {
      log.error("Could not save Viewer state to \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}

struct SavedViewerFileTab: Codable, Equatable {
  let path: String
  let isPinned: Bool
  let isSelected: Bool
}
