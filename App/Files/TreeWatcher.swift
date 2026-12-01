import CoreServices
import Foundation

/// Yields once when live and again after any change anywhere under `directory`, `.git` included, so a commit or a stage counts. A
/// burst collapses into one pending change; ending the iteration releases the stream.
func treeChanges(in directory: URL) -> AsyncStream<Void> {
  AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
    let watch = TreeWatch(directory: directory, continuation: continuation)
    continuation.onTermination = { _ in watch.queue.async { watch.stop() } }
    watch.queue.async { watch.start() }
  }
}

/// One recursive FSEvents stream, confined to its own queue.
private final class TreeWatch: @unchecked Sendable {
  let queue = DispatchQueue(label: "Theseus.TreeWatch", qos: .utility)
  private let directory: URL
  private let continuation: AsyncStream<Void>.Continuation
  private var stream: FSEventStreamRef?
  private var isStopped = false

  init(directory: URL, continuation: AsyncStream<Void>.Continuation) {
    self.directory = directory
    self.continuation = continuation
  }

  func start() {
    guard !isStopped else { return }

    defer { continuation.yield() }
    var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
      guard let info else { return }

      Unmanaged<TreeWatch>.fromOpaque(info).takeUnretainedValue().continuation.yield()
    }
    guard let stream = FSEventStreamCreate(nil, callback, &context, [directory.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }

    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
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
