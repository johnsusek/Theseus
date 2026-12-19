import Foundation
import Synchronization
import TheseusCore

/// Serializes a runner's writes with its folder watcher off the main actor.
actor ArtifactDataStore {
  private let folder: URL
  private let active = Mutex(true)
  private var snapshot = ArtifactRoutes.Snapshot()
  private var revision = -1

  init(folder: URL) { self.folder = folder }

  nonisolated func stop() { active.withLock { $0 = false } }

  func files(always: Bool = false, names: Set<String>? = nil) throws -> Data? {
    guard active.withLock({ $0 }) else { throw CancellationError() }

    var updated = snapshot

    if let names, snapshot.listingFailure == nil {
      for name in names where ArtifactRoutes.dataFile(name, in: folder) != nil {
        read(name, into: &updated)
      }
    } else {
      updated = ArtifactRoutes.dataFiles(in: folder, keeping: snapshot)
    }

    guard always || updated != snapshot else { return nil }

    snapshot = updated
    return try JSONEncoder().encode(RunnerFiles(revision: nextRevision(), files: snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure))
  }

  func write(_ name: String, data: Data, expected: Data?, fileLimit: Int, folderLimit: Int) throws -> (Data, String?) {
    guard active.withLock({ $0 }) else { throw CancellationError() }
    guard ArtifactRoutes.dataFile(name, in: folder) != nil else { throw ToolFailure("\(name) is not a data file name.") }

    var updated = snapshot
    var failure: String?

    do {
      let others = snapshot.files.reduce(0) { total, entry in total + (entry.key == name ? 0 : entry.value.count) }
      guard data.count <= fileLimit else { throw ToolFailure("it is larger than 1 MB") }
      guard others + data.count <= folderLimit else { throw ToolFailure("the artifact's data files would pass 10 MB") }

      try active.withLock { running in
        guard running else { throw CancellationError() }

        try ArtifactRoutes.saveData(name, data, replacing: expected, in: folder)
      }
      updated.files[name] = data
      updated.failures[name] = nil
    } catch {
      failure = "\(name) not written: \(error.localizedDescription)"
      read(name, into: &updated)
    }

    snapshot = updated
    let change = RunnerFileChange(revision: nextRevision(), name: name, data: snapshot.files[name], failure: snapshot.failures[name])
    return (try JSONEncoder().encode(change), failure)
  }

  private func read(_ name: String, into updated: inout ArtifactRoutes.Snapshot) {
    do {
      updated.files[name] = try ArtifactRoutes.readData(name, in: folder)
      updated.failures[name] = nil
    } catch {
      updated.failures[name] = error.localizedDescription
    }
  }

  private func nextRevision() -> Int {
    revision = max(revision + 1, Int(DispatchTime.now().uptimeNanoseconds))
    return revision
  }
}
