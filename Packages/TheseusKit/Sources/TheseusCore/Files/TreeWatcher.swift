import CoreServices
import Foundation
import Synchronization

/// Tree streams started and not yet released. FSEvents refuses new streams once a process holds about 300, folder listings included.
public let openTreeStreams = Mutex(0)

/// Yields once when live and again after any change anywhere under `directory`, `.git` included, so a commit or a stage counts. A
/// burst collapses into one pending change; ending the iteration releases the stream.
public func treeChanges(in directory: URL, matching subtree: URL? = nil) -> AsyncStream<Void> {
  treeChanges(in: directory, matching: subtree, filter: nil)
}

typealias TreeEventFilter = @Sendable (_ relativePath: Substring, _ flags: FSEventStreamEventFlags) -> Bool

func treeChanges(in directory: URL, matching subtree: URL?, filter: TreeEventFilter?) -> AsyncStream<Void> {
  AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
    let watch = TreeWatch(directory: directory, subtree: subtree, filter: filter, continuation: continuation)
    continuation.onTermination = { _ in watch.queue.async { watch.stop() } }
    watch.queue.async { watch.start() }
  }
}

/// One recursive FSEvents stream, confined to its own queue.
private final class TreeWatch: @unchecked Sendable {
  let queue = DispatchQueue(label: "Theseus.TreeWatch", qos: .utility)
  private let directory: URL
  private let scope: URL?
  private let filter: TreeEventFilter?
  private var subtree: String?
  private let continuation: AsyncStream<Void>.Continuation
  private var stream: FSEventStreamRef?
  private var isStopped = false

  init(directory: URL, subtree: URL?, filter: TreeEventFilter?, continuation: AsyncStream<Void>.Continuation) {
    self.directory = directory
    scope = subtree?.standardizedFileURL
    self.filter = filter
    self.continuation = continuation
  }

  func start() {
    guard !isStopped else { return }

    defer { continuation.yield() }
    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }

      let watch = Unmanaged<TreeWatch>.fromOpaque(info).takeUnretainedValue()

      if let subtree = watch.subtree {
        let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        guard (0..<count).contains(where: { index in
          let path = String(cString: paths[index])
          let event = flags[index]
          let prefix = subtree == "/" ? "/" : subtree + "/"

          if event & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 { return true }
          if path == subtree { return watch.filter?("", event) ?? true }
          if path.hasPrefix(prefix) { return watch.filter?(path.dropFirst(prefix.count), event) ?? true }

          return path == "/" || subtree.hasPrefix(path + "/")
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
      log.error("Could not create a file watcher for \(root.path, privacy: .public), \(openTreeStreams.withLock { $0 }) tree streams open")
      return
    }

    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      log.error("Could not start the file watcher for \(root.path, privacy: .public), \(openTreeStreams.withLock { $0 }) tree streams open")
      return
    }

    self.stream = stream
    let count = openTreeStreams.withLock { count in
      count += 1
      return count
    }
    log.debug("Watching \(root.path, privacy: .public), \(count) tree streams open")
  }

  func stop() {
    isStopped = true
    guard let stream else { return }

    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
    openTreeStreams.withLock { $0 -= 1 }
  }
}
