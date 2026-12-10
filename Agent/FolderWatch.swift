import CoreServices
import Foundation

/// An FSEvents stream over some paths that hands each batch of changed paths to `onChange`. It stops when released.
final class FolderWatch: @unchecked Sendable {
  let paths: [String]
  private var stream: FSEventStreamRef?
  private let onChange: @Sendable ([String]) -> Void

  init?(_ paths: [String], latency: Double = 0.3, onChange: @escaping @Sendable ([String]) -> Void) {
    self.paths = paths
    self.onChange = onChange
    var context = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
    context.info = Unmanaged.passUnretained(self).toOpaque()
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)

    let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
      guard let info else { return }

      let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
      let changed = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
      watch.onChange(Array(changed.prefix(count)))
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
