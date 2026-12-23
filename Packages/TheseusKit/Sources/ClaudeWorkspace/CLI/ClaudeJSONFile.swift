import Foundation

/// Changes one of the CLI's JSON files in place: its global config or a settings file. An edit rewrites only the text of the key it
/// changes, so the rest of the file keeps its bytes: its key order, spacing and number spellings stay as the CLI or the user left them.
public enum ClaudeJSONFile {
  /// Why a file could not be read or changed; the app gives each its text.
  public enum Failure: Error, Sendable, Equatable {
    /// Another process held `<file>.lock` for the whole wait.
    case locked(URL)
    /// The file's top level is not a JSON object.
    case notObject(URL)
    /// The value at `key` in the file is not the object or array an edit goes through.
    case mismatch(URL, key: String)
  }

  /// One change, at a path of object keys from the file's top level. A missing object on the path is created.
  public enum Edit: Sendable, Equatable {
    /// Sets the key at the path to the Boolean.
    case set([String], to: Bool)
    /// Adds the string to the array at the path unless it holds it already, creating the array.
    case insert(String, into: [String])
    /// Takes every copy of the string out of the array at the path; a missing array stays missing.
    case remove(String, from: [String])
    /// Takes the key at the path out of its object, with its value; a missing key stays missing.
    case delete([String])

    var path: [String] {
      switch self {
      case .set(let path, _), .insert(_, let path), .remove(_, let path), .delete(let path): path
      }
    }
  }

  private static let queue = WriteQueue()

  /// Applies `edits` to the file, a missing or blank one as an empty object, and writes it back atomically through a symlink to its
  /// target, keeping its permissions. Updates run one at a time, each reading the file as it starts. `locked` holds the CLI's own lock
  /// on the file while it reads and writes, as for its global config, so a running CLI's change is not lost.
  public static func update(_ file: URL, locked: Bool = false, _ edits: [Edit]) async throws {
    try await queue.run {
      let lock = URL(filePath: file.path + ".lock")

      if locked { try await acquire(lock, of: file) }

      defer {
        if locked { release(lock) }
      }

      try write(edits, to: file)
    }
  }

  /// The file's top-level object; empty for a missing or blank file. One that is not an object throws.
  public static func read(_ file: URL) throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [:] }

    return try object(in: Data(contentsOf: file), file: file)
  }

  private static func object(in data: Data, file: URL) throws -> [String: Any] {
    guard !data.allSatisfy(JSONText.isSpace) else { return [:] }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.notObject(file) }

    return object
  }

  private static func write(_ edits: [Edit], to file: URL) throws {
    let target = file.resolvingSymlinksInPath()
    var permissions: Any?
    var data = Data()

    do {
      permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
      data = try Data(contentsOf: target)
    } catch CocoaError.fileReadNoSuchFile {
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    _ = try object(in: data, file: file)
    var text = JSONText(bytes: data.allSatisfy(JSONText.isSpace) ? Array("{}\n".utf8) : Array(data))

    for edit in edits { try text.apply(edit, file: file) }

    let changed = Data(text.bytes)
    guard changed != data else { return }

    try changed.write(to: target, options: .atomic)

    if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
  }

  /// The CLI locks a file the way the `proper-lockfile` package does: `mkdir` of `<file>.lock`, stale after ten seconds. A lock the
  /// other process removes while this one looks at it counts as released.
  private static func acquire(_ lock: URL, of file: URL) async throws {
    for _ in 0..<50 {
      do {
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        return
      } catch CocoaError.fileWriteFileExists {
      }

      do {
        let modified = try FileManager.default.attributesOfItem(atPath: lock.path)[.modificationDate] as? Date

        if let modified, Date.now.timeIntervalSince(modified) > 10 {
          try FileManager.default.removeItem(at: lock)
          continue
        }
      } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        continue
      }

      try await Task.sleep(for: .milliseconds(100))
    }

    throw Failure.locked(file)
  }

  private static func release(_ lock: URL) {
    do {
      try FileManager.default.removeItem(at: lock)
    } catch {
      log.error("Config lock \(lock.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
  }
}

/// Runs updates one after another, each starting once the one before has finished, though they wait for locks and sleep in between.
private actor WriteQueue {
  private var last: Task<Void, Never>?

  func run(_ work: @escaping @Sendable () async throws -> Void) async throws {
    let previous = last
    let task = Task {
      await previous?.value
      try await work()
    }
    last = Task { _ = await task.result }
    try await task.value
  }
}
