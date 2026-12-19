import Foundation

/// Reuses file stats while the projects tree has a live watcher. Paths outside that tree are read on demand.
struct SearchFileMetadata {
  struct File: Equatable {
    let size: Int
    let modified: Date
    let inode: UInt64
    let device: UInt64

    var stamp: String { "\(size):\(modified.timeIntervalSinceReferenceDate):\(device):\(inode)" }
    var sizeAndDate: String { "\(size):\(modified.timeIntervalSinceReferenceDate)" }
  }

  enum Stat: Equatable {
    case present(File)
    case missing
    case unreadable
  }

  private let prefix: String
  private var watching = false
  private var cached: [String: Stat] = [:]

  init(directory: URL) {
    let path = directory.standardizedFileURL.path
    prefix = path == "/" ? path : path + "/"
  }

  mutating func update(_ change: TreeFileChange) {
    switch change {
    case .watching:
      cached.removeAll()
      watching = true
    case .rescan:
      cached.removeAll()
    case .unavailable:
      cached.removeAll()
      watching = false
    case .paths(let files, let subtrees):
      for path in files { cached[path] = nil }

      for subtree in subtrees {
        let prefix = subtree + "/"
        cached = cached.filter { $0.key != subtree && !$0.key.hasPrefix(prefix) }
      }
    }
  }

  mutating func stat(_ file: URL) -> Stat {
    let path = file.standardizedFileURL.path
    let relative = watching && path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil

    if let relative, let known = cached[relative] { return known }

    let state: Stat

    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      guard let size = attributes[.size] as? NSNumber, let modified = attributes[.modificationDate] as? Date,
            let inode = attributes[.systemFileNumber] as? NSNumber, let device = attributes[.systemNumber] as? NSNumber else { return .unreadable }

      state = .present(File(size: size.intValue, modified: modified, inode: inode.uint64Value, device: device.uint64Value))
    } catch CocoaError.fileReadNoSuchFile {
      state = .missing
    } catch CocoaError.fileNoSuchFile {
      state = .missing
    } catch {
      log.error("Search could not inspect \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      state = .unreadable
    }

    if let relative, state != .unreadable { cached[relative] = state }

    return state
  }
}
