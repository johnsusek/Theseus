import Foundation
import Synchronization

/// Serializes a runner's writes with its folder watcher off the main actor.
package actor AppletDataStore {
  private let folder: URL
  private let limits: ArtifactDataLimits
  private let active = Mutex(true)
  private var snapshot = ArtifactRoutes.Snapshot()
  private var revision = -1

  package init(folder: URL) {
    self.folder = folder
    limits = .of(folder)
  }

  package nonisolated func stop() { active.withLock { $0 = false } }

  /// Every data file, read again: the snapshot a build loads with.
  package func files() throws -> Data {
    guard active.withLock({ $0 }) else { throw CancellationError() }

    snapshot = ArtifactRoutes.dataFiles(in: folder, keeping: snapshot)
    return try JSONEncoder().encode(RunnerFiles(revision: nextRevision(), files: snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure))
  }

  /// The data files among `names` that changed since the last snapshot or change sent, or among all of them when `names` is nil, as
  /// an encoded RunnerFileChanges; nil when none did. A collection's name lists its folder again.
  package func changes(names: Set<String>?) throws -> Data? {
    guard active.withLock({ $0 }) else { throw CancellationError() }

    let updated = names.map { snapshot.reading($0, in: folder) } ?? ArtifactRoutes.dataFiles(in: folder, keeping: snapshot)
    let changed = updated.changedNames(from: snapshot)
    guard !changed.isEmpty || updated.listingFailure != snapshot.listingFailure else { return nil }

    snapshot = updated
    return try encodedChanges(changed)
  }

  /// Writes a data file, or with nil data removes a record, when it still holds `expected`. Returns the file as it is afterwards, and
  /// why the change failed.
  package func write(_ name: String, data: Data?, expected: Data?) throws -> (Data, String?) {
    guard active.withLock({ $0 }) else { throw CancellationError() }
    guard ArtifactRoutes.dataFile(name, in: folder) != nil, data != nil || ArtifactRoutes.record(name) != nil else { throw ToolFailure("\(name) is not a data file name.") }

    var updated = snapshot
    var failure: String?

    let aliases = ArtifactRoutes.aliases(of: name, among: snapshot.files.keys, in: folder)

    // A name that differs only in case is the same file, so it neither counts twice nor stays listed beside the new name.
    for alias in aliases {
      updated.files[alias] = nil
      updated.failures[alias] = nil
    }

    do {
      if let data { try limits.check(name, data, among: updated.files) }

      try active.withLock { running in
        guard running else { throw CancellationError() }

        try ArtifactRoutes.saveData(name, data, replacing: expected, in: folder)
      }
      updated.files[name] = data
      updated.failures[name] = nil
    } catch {
      failure = "\(name) not \(data == nil ? "removed" : "written"): \(error.localizedDescription)"
      ArtifactRoutes.read(name, in: folder, into: &updated, keeping: snapshot)
    }

    snapshot = updated
    return (try encodedChanges(aliases.union([name])), failure)
  }

  /// An applet's attachments, each unused while no data file in the snapshot holds its path.
  package func attachments() throws -> [AppletAttachments.Attachment] {
    guard active.withLock({ $0 }) else { throw CancellationError() }

    return try AppletAttachments(folder: folder).list(data: snapshot.files)
  }

  /// Runs a batch between the runner's own writes, so neither sees the other half done.
  package func writeBatch(_ changes: [String: Data?], replacing expected: [String: Data?]) throws {
    try active.withLock { running in
      guard running else { throw CancellationError() }

      try ArtifactRoutes.saveBatch(changes, replacing: expected, in: folder)
    }
  }

  private func encodedChanges(_ names: Set<String>) throws -> Data {
    let files = names.sorted().map { RunnerFileChanges.File(name: $0, data: snapshot.files[$0], failure: snapshot.failures[$0]) }
    return try JSONEncoder().encode(RunnerFileChanges(revision: nextRevision(), files: files, listingFailure: snapshot.listingFailure))
  }

  private func nextRevision() -> Int {
    revision = max(revision + 1, Int(DispatchTime.now().uptimeNanoseconds))
    return revision
  }
}
