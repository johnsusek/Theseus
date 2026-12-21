import Foundation

/// Changes one of the CLI's JSON files in place: its global config or a settings file. Keys the change leaves alone keep their values,
/// though not their order, since Foundation writes a dictionary's keys in an order of its own.
public enum ClaudeJSONFile {
  struct LockTimeout: LocalizedError {
    let lock: URL
    var errorDescription: String? { "\(lock.path) is held by another process." }
  }

  struct NotObject: LocalizedError {
    let file: URL
    var errorDescription: String? { "\(file.path) does not hold a JSON object." }
  }

  /// Reads the file's object, a missing file as empty, hands it to `change` and writes it back atomically through a symlink to its
  /// target, keeping its permissions. `locked` holds the CLI's own lock on the file while it reads and writes, as for its global config,
  /// so a running CLI's change is not lost.
  public static func update(_ file: URL, locked: Bool = false, _ change: (inout [String: Any]) -> Void) async throws {
    let lock = URL(filePath: file.path + ".lock")

    if locked { try await acquire(lock) }

    defer {
      if locked { release(lock) }
    }

    var contents = try read(file)
    change(&contents)

    let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .withoutEscapingSlashes])
    let target = file.resolvingSymlinksInPath()
    var permissions: Any?

    do {
      permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
    } catch CocoaError.fileReadNoSuchFile {
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    } catch {
      log.error("Config \(target.path, privacy: .public) permissions not read: \(error.localizedDescription, privacy: .public)")
    }

    try data.write(to: target, options: .atomic)

    if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
  }

  /// The file's top-level object; empty for a missing file. One that is not an object throws.
  public static func read(_ file: URL) throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }

    guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else { throw NotObject(file: file) }

    return object
  }

  /// The CLI locks a file the way the `proper-lockfile` package does: `mkdir` of `<file>.lock`, stale after ten seconds.
  private static func acquire(_ lock: URL) async throws {
    for _ in 0..<50 {
      do {
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        return
      } catch CocoaError.fileWriteFileExists {
      }

      let modified = try FileManager.default.attributesOfItem(atPath: lock.path)[.modificationDate] as? Date

      if let modified, Date.now.timeIntervalSince(modified) > 10 {
        try FileManager.default.removeItem(at: lock)
        continue
      }

      try await Task.sleep(for: .milliseconds(100))
    }

    throw LockTimeout(lock: lock)
  }

  private static func release(_ lock: URL) {
    do {
      try FileManager.default.removeItem(at: lock)
    } catch {
      log.error("Config lock \(lock.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }
}
