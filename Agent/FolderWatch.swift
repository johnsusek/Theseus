import CoreServices
import Foundation

/// An FSEvents stream over some paths that hands each batch of changed paths to `onChange`. It stops when released.
final class FolderWatch: @unchecked Sendable {
  /// The stream's context holds this retained, apart from the watch, so a callback in flight while the watch is freed still has it.
  private final class Handler {
    let onChange: @Sendable ([String]) -> Void

    init(_ onChange: @escaping @Sendable ([String]) -> Void) { self.onChange = onChange }
  }

  let paths: [String]
  private var stream: FSEventStreamRef?

  init?(_ paths: [String], latency: Double = 0.3, onChange: @escaping @Sendable ([String]) -> Void) {
    self.paths = paths
    let handler = Unmanaged.passRetained(Handler(onChange))
    var context = FSEventStreamContext(version: 0, info: handler.toOpaque(), retain: { info in
      guard let info else { return nil }

      return UnsafeRawPointer(Unmanaged<Handler>.fromOpaque(info).retain().toOpaque())
    }, release: { info in
      guard let info else { return }

      Unmanaged<Handler>.fromOpaque(info).release()
    }, copyDescription: nil)
    defer { handler.release() }
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)

    let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
      guard let info else { return }

      let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
      let changed = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
      handler.onChange(Array(changed.prefix(count)))
    }

    guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return nil }

    self.stream = stream
    FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "net.johnsolo.TheseusAgent.watch"))
    FSEventStreamStart(stream)
  }

  deinit {
    guard let stream else { return }

    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }
}
