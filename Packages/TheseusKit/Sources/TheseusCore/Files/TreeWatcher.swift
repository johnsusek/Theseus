import CoreServices
import Foundation

/// Yields once when live and again after any change anywhere under `directory`, `.git` included, so a commit or a stage counts. A
/// burst collapses into one pending change; ending the iteration releases the stream.
public func treeChanges(in directory: URL, matching subtree: URL? = nil) -> AsyncStream<Void> {
  AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
    let watch = TreeWatch(directory: directory, subtree: subtree, continuation: continuation)
    continuation.onTermination = { _ in watch.queue.async { watch.stop() } }
    watch.queue.async { watch.start() }
  }
}

/// One recursive FSEvents stream, confined to its own queue.
private final class TreeWatch: @unchecked Sendable {
  let queue = DispatchQueue(label: "Theseus.TreeWatch", qos: .utility)
  private let directory: URL
  private let scope: URL?
  private var subtree: String?
  private let continuation: AsyncStream<Void>.Continuation
  private var stream: FSEventStreamRef?
  private var isStopped = false

  init(directory: URL, subtree: URL?, continuation: AsyncStream<Void>.Continuation) {
    self.directory = directory
    scope = subtree?.standardizedFileURL
    self.continuation = continuation
  }

  func start() {
    guard !isStopped else { return }

    defer { continuation.yield() }
    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
      guard let info else { return }

      let watch = Unmanaged<TreeWatch>.fromOpaque(info).takeUnretainedValue()

      if let subtree = watch.subtree {
        let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        guard (0..<count).contains(where: { index in
          let path = String(cString: paths[index])
          return path == subtree || path.hasPrefix(subtree + "/") || path == "/" || subtree.hasPrefix(path + "/")
        }) else { return }
      }

      watch.continuation.yield()
    }

    var root = directory

    while scope != nil, root.path != "/", !FileManager.default.fileExists(atPath: root.path) {
      root.deleteLastPathComponent()
    }

    if let scope {
      // FSEvents names physical paths. Resolve the existing root even when the scope does not exist yet.
      let physical = root.withUnsafeFileSystemRepresentation { path -> String in
        guard let path, let resolved = realpath(path, nil) else { return root.path }
        defer { free(resolved) }

        return String(cString: resolved)
      }
      let suffix = scope.path.dropFirst(root.path == "/" ? 0 : root.path.count)
      subtree = (physical == "/" ? "" : physical) + suffix
    }

    let flags = kFSEventStreamCreateFlagNoDefer | (subtree == nil ? 0 : kFSEventStreamCreateFlagFileEvents)
    guard let stream = FSEventStreamCreate(nil, callback, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(flags)) else {
      log.error("Could not create a file watcher for \(root.path)")
      return
    }

    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      log.error("Could not start the file watcher for \(root.path)")
      return
    }

    self.stream = stream
  }

  func stop() {
    isStopped = true
    guard let stream else { return }

    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
  }
}
