import Foundation

/// The pages users opened in each conversation's Viewer, by session id, in a file beside the workspace's records.
@MainActor
final class OpenedPages {
  private let file: URL
  private var pages: [String: [OpenedPage]] = [:]

  init(file: URL) {
    self.file = file
    guard FileManager.default.fileExists(atPath: file.path) else { return }

    do {
      pages = try JSONDecoder().decode([String: [OpenedPage]].self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read the Viewer's pages at \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  subscript(session: String) -> [OpenedPage] {
    get { pages[session] ?? [] }
    set {
      guard newValue != self[session] else { return }

      pages[session] = newValue.isEmpty ? nil : newValue
      save()
    }
  }

  private func save() {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(pages).write(to: file, options: .atomic)
    } catch {
      log.error("Could not save the Viewer's pages to \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
