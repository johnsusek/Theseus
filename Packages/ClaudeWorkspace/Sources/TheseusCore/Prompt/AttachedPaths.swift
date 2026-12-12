import Foundation

/// The paths each prompt sent with attached files names on its first line, by the uuid the prompt was sent under, in a file beside the
/// workspace's records. The CLI saves a prompt that opens a turn under that uuid and a fork keeps it, so the transcript finds the
/// prompt's paths by it.
@MainActor
public final class AttachedPaths {
  private let file: URL
  public private(set) var all: [String: [String]] = [:]

  public init(directory: URL) {
    file = directory.appending(path: "attached-paths.json")
    guard FileManager.default.fileExists(atPath: file.path) else { return }

    do {
      all = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read the prompts' attached paths at \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Keeps the paths a prompt goes out with. No paths, as for a prompt that was not sent after all, keeps nothing.
  public func record(_ paths: [String], for uuid: String) {
    guard paths != all[uuid] ?? [] else { return }

    all[uuid] = paths.isEmpty ? nil : paths
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(all).write(to: file, options: .atomic)
    } catch {
      log.error("Could not save the prompts' attached paths to \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
