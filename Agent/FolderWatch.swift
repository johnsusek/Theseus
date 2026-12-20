import CoreServices
import Foundation

/// An FSEvents stream over some paths that hands each batch of changes to `onChange`. It stops when released.
final class FolderWatch: @unchecked Sendable {
  struct Change: Sendable {
    let path: String
    /// FSEvents numbers events in the order they happened, across the whole system.
    let id: FSEventStreamEventId
  }

  /// The stream's context holds this retained, apart from the watch, so a callback in flight while the watch is freed still has it.
  private final class Handler {
    let onChange: @Sendable ([Change]) -> Void

    init(_ onChange: @escaping @Sendable ([Change]) -> Void) { self.onChange = onChange }
  }

  let paths: [String]
  private var stream: FSEventStreamRef?

  init?(_ paths: [String], latency: Double = 0.3, onChange: @escaping @Sendable ([Change]) -> Void) {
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

    let callback: FSEventStreamCallback = { _, info, count, paths, _, ids in
      guard let info else { return }

      let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
      let changed = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
      handler.onChange(changed.prefix(count).enumerated().map { Change(path: $0.element, id: ids[$0.offset]) })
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
