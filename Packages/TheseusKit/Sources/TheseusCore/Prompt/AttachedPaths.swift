import Foundation
import TheseusStorage

/// The paths each prompt sent with attached files names on its first line, by the uuid the prompt was sent under, in a file beside the
/// workspace's records. The CLI saves a prompt that opens a turn under that uuid and a fork keeps it, so the transcript finds the
/// prompt's paths by it.
@MainActor
public final class AttachedPaths {
  private var stored: StoredValue<[String: [String]]>
  public var all: [String: [String]] { stored.value }

  public init(directory: URL) { stored = StoredValue(StoreFile(directory.appending(path: "attached-paths.json")), default: [:]) }

  /// Keeps the paths a prompt goes out with. No paths, as for a prompt that was not sent after all, keeps nothing.
  public func record(_ paths: [String], for uuid: String) {
    guard paths != all[uuid] ?? [] else { return }

    stored.value[uuid] = paths.isEmpty ? nil : paths

    do {
      try stored.save()
    } catch {
      log.error("Could not save the prompts' attached paths to \(self.stored.file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
