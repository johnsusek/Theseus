import CoreServices
import Foundation
import Synchronization

/// Tree streams started and not yet released. FSEvents refuses new streams once a process holds 512, folder listings included.
public let openTreeStreams = Mutex(0)

/// Yields once when live and again after any change anywhere under `directory`, `.git` included, so a commit or a stage counts. A
/// burst collapses into one pending change; ending the iteration releases the stream.
public func treeChanges(in directory: URL, matching subtree: URL? = nil) -> AsyncStream<Void> {
  treeChanges(in: directory, matching: subtree, filter: nil)
}

typealias TreeEventFilter = @Sendable (_ relativePath: Substring, _ flags: FSEventStreamEventFlags) -> Bool

func treeChanges(in directory: URL, matching subtree: URL?, filter: TreeEventFilter?) -> AsyncStream<Void> {
  AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
    let watch = TreeWatch(directory: directory, subtree: subtree, filter: filter, detailed: false) { _ in continuation.yield() }
    continuation.onTermination = { _ in watch.queue.async { watch.stop() } }
    watch.queue.async { watch.start() }
  }
}

/// What a detailed tree watch reports.
public enum TreeFileChange: Sendable {
  /// The stream started.
  case watching
  /// FSEvents lost track of what changed, so everything under the subtree may have.
  case rescan
  /// The stream could not start, or its root moved or its volume went away.
  case unavailable
  /// Files that changed, and folders created, removed or renamed, as paths relative to the subtree.
  case paths(files: Set<String>, subtrees: Set<String>)
}

/// Yields ``TreeFileChange/watching`` or ``TreeFileChange/unavailable`` first, then what changed under `subtree`, or `directory` when
/// nil. Ending the iteration releases the stream.
public func treeFileChanges(in directory: URL, matching subtree: URL? = nil) -> AsyncStream<TreeFileChange> {
  AsyncStream { continuation in
    let watch = TreeWatch(directory: directory, subtree: subtree ?? directory, filter: nil, detailed: true) { change in continuation.yield(change) }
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
  private let detailed: Bool
  private var subtree: String?
  private let changed: @Sendable (TreeFileChange) -> Void
  private var stream: FSEventStreamRef?
  private var isStopped = false

  init(directory: URL, subtree: URL?, filter: TreeEventFilter?, detailed: Bool, changed: @escaping @Sendable (TreeFileChange) -> Void) {
    self.directory = directory
    scope = subtree?.standardizedFileURL
    self.filter = filter
    self.detailed = detailed
    self.changed = changed
  }

  func start() {
    guard !isStopped else { return }

    defer { changed(stream == nil ? .unavailable : .watching) }
    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }

      let watch = Unmanaged<TreeWatch>.fromOpaque(info).takeUnretainedValue()

      if watch.detailed {
        watch.fileEvents(count: count, paths: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), flags: flags)
        return
      }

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

      watch.changed(.rescan)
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

    let flags = kFSEventStreamCreateFlagNoDefer | (subtree == nil ? 0 : kFSEventStreamCreateFlagFileEvents) | (detailed ? kFSEventStreamCreateFlagWatchRoot : 0)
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

  private func fileEvents(count: Int, paths: UnsafePointer<UnsafePointer<CChar>>, flags: UnsafePointer<FSEventStreamEventFlags>) {
    guard let subtree else { return }

    let prefix = subtree == "/" ? "/" : subtree + "/"
    let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount)
    let rescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagEventIdsWrapped)
    let moved = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
    let directory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
    var files: Set<String> = []
    var subtrees: Set<String> = []
    var needsScan = false

    for index in 0..<count {
      let flag = flags[index]

      if flag & lost != 0 { return changed(.unavailable) }

      let path = String(cString: paths[index])

      if flag & rescan != 0 || path == subtree || subtree.hasPrefix(path + "/") {
        needsScan = true
      } else if path.hasPrefix(prefix) {
        if flag & directory == 0 {
          files.insert(String(path.dropFirst(prefix.count)))
        } else if flag & moved != 0 {
          subtrees.insert(String(path.dropFirst(prefix.count)))
        }
      }
    }

    if needsScan { changed(.rescan) } else if !files.isEmpty || !subtrees.isEmpty { changed(.paths(files: files, subtrees: subtrees)) }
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
