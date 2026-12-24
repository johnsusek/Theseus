import Foundation
import TheseusStorage

/// The paths each prompt sent with attached files names on its first line, by the session it was sent in and the uuid it was sent
/// under, in `prompt-paths.json` beside the workspace's records. The CLI saves a prompt that opens a turn under that uuid and a fork keeps it, so
/// the transcript finds the prompt's paths by it, in any session.
@MainActor
public final class AttachedPaths {
  private var stored: StoredValue<[String: [String: [String]]]>
  /// Every session's prompts' paths by prompt uuid.
  public private(set) var byPrompt: [String: [String]] = [:]

  /// Reads `prompt-paths.json` in `directory`.
  public init(directory: URL) {
    stored = StoredValue(StoreFile(directory.appending(path: "prompt-paths.json")), default: [:])
    byPrompt = Self.flatten(stored.value)
  }

  /// Keeps the paths a prompt goes out with in `session`. No paths keeps nothing.
  public func record(_ paths: [String], for uuid: String, in session: String) {
    guard paths != stored.value[session]?[uuid] ?? [] else { return }

    save { $0[session, default: [:]][uuid] = paths.isEmpty ? nil : paths }
  }

  /// Forgets the paths of a prompt that was not sent after all.
  public func remove(_ uuid: String) {
    guard byPrompt[uuid] != nil else { return }

    save { all in
      for session in all.keys { all[session]?[uuid] = nil }
    }
  }

  /// The sessions that sent a prompt with paths.
  var sessionIds: Set<String> { Set(stored.value.keys) }

  func forget(_ sessions: Set<String>) {
    guard !sessionIds.isDisjoint(with: sessions) else { return }

    save { all in all = all.filter { !sessions.contains($0.key) } }
  }

  /// Gives a fork the paths of `source`'s prompts, which its transcript carries under the same uuids.
  func copy(from source: String, to fork: String) {
    guard let prompts = stored.value[source] else { return }

    save { $0[fork, default: [:]].merge(prompts) { kept, _ in kept } }
  }

  /// A failed save is logged, and the change holds until the app quits.
  private func save(_ change: (inout [String: [String: [String]]]) -> Void) {
    change(&stored.value)
    stored.value = stored.value.filter { !$0.value.isEmpty }
    byPrompt = Self.flatten(stored.value)

    do {
      try stored.save()
    } catch {
      log.error("Could not save the prompts' attached paths to \(self.stored.file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func flatten(_ all: [String: [String: [String]]]) -> [String: [String]] {
    all.values.reduce(into: [:]) { flat, prompts in flat.merge(prompts) { first, _ in first } }
  }
}
