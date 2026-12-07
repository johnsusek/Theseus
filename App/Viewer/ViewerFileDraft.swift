import Darwin
import Foundation
import UniformTypeIdentifiers

/// A Viewer edit and the exact version of the file it was based on.
@MainActor
final class ViewerFileDraft {
  enum Failure: LocalizedError, Equatable {
    case unsupported
    case readOnly
    case changedOnDisk

    var errorDescription: String? {
      switch self {
      case .unsupported: String(localized: .viewerEditorUnsupported)
      case .readOnly: String(localized: .viewerEditorReadOnly)
      case .changedOnDisk: String(localized: .viewerEditorChangedOnDisk)
      }
    }
  }

  private struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ status: stat) {
      device = status.st_dev
      inode = status.st_ino
    }
  }

  private struct Snapshot {
    let destination: URL
    let identity: Identity
    let bytes: Data
    let text: String

    func matches(_ other: Snapshot) -> Bool { destination == other.destination && identity == other.identity && bytes == other.bytes }
  }

  private static let bom = Data([0xEF, 0xBB, 0xBF])
  private static let sampleLimit = 4096
  let url: URL
  var text: String
  private var baseline: Snapshot

  // String equality ignores differences between canonically equivalent Unicode sequences. Saving must preserve the bytes.
  var isDirty: Bool { !text.utf8.elementsEqual(baseline.text.utf8) }

  init(contentsOf url: URL) throws {
    let snapshot = try Self.snapshot(at: url)

    try Self.requireWritable(snapshot.destination)
    self.url = url
    baseline = snapshot
    text = snapshot.text
  }

  /// A quick check for menu validation. Opening the editor validates the entire file.
  static func canEdit(_ url: URL) -> Bool {
    guard let (destination, handle, status) = try? openFile(at: url),
          (try? requireWritable(destination)) != nil,
          let sample = try? handle.read(upToCount: sampleLimit) ?? Data(),
          hasTextBytes(sample) else { return false }

    if String(data: sample, encoding: .utf8) != nil { return true }

    // The sample may end in the middle of a UTF-8 scalar.
    return status.st_size > sample.count && (1...3).contains { String(data: sample.dropLast($0), encoding: .utf8) != nil }
  }

  /// Replaces the file only while it still matches the version loaded in the editor.
  func save() throws {
    guard isDirty else { return }

    let destination = baseline.destination
    guard FileManager.default.fileExists(atPath: destination.path) else { throw Failure.changedOnDisk }

    try Self.requireWritable(destination)
    let manager = FileManager.default
    let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
    defer { try? manager.removeItem(at: staging) }

    let replacement = staging.appending(path: "File")
    let bytes = baseline.bytes.starts(with: Self.bom) ? Self.bom + Data(text.utf8) : Data(text.utf8)
    guard Self.hasTextBytes(bytes) else { throw Failure.unsupported }

    try bytes.write(to: replacement, options: .withoutOverwriting)
    let replacementIdentity = Identity(try Self.status(at: replacement))

    // Check again after staging so time spent writing the replacement does not widen the race with another writer.
    let current = try currentSnapshot()
    guard baseline.matches(current) else { throw Failure.changedOnDisk }

    try Self.requireWritable(destination)
    _ = try manager.replaceItemAt(destination, withItemAt: replacement)
    let savedIdentity = (try? Self.status(at: destination)).map(Identity.init) ?? replacementIdentity
    baseline = Snapshot(destination: destination, identity: savedIdentity, bytes: bytes, text: text)
  }

  @discardableResult
  func refreshFromDisk() throws -> Bool {
    let current = try currentSnapshot()
    guard !baseline.matches(current) else { return false }
    guard !isDirty else { throw Failure.changedOnDisk }

    baseline = current
    text = current.text
    return true
  }

  private func currentSnapshot() throws -> Snapshot {
    do {
      return try Self.snapshot(at: url)
    } catch Failure.unsupported {
      throw Failure.changedOnDisk
    } catch let failure as POSIXError where [.ENOENT, .ENOTDIR, .ELOOP].contains(failure.code) {
      throw Failure.changedOnDisk
    }
  }

  private static func snapshot(at url: URL) throws -> Snapshot {
    let (destination, handle, before) = try openFile(at: url)
    let bytes = try handle.readToEnd() ?? Data()
    let after = try status(of: handle)
    let identity = Identity(before)

    guard before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
          before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
          after.st_size == bytes.count, destination == url.resolvingSymlinksInPath(),
          identity == Identity(try status(at: destination)) else { throw Failure.changedOnDisk }

    let content = bytes.starts(with: bom) ? bytes.dropFirst(bom.count) : bytes[...]
    guard hasTextBytes(content), let text = String(validating: content, as: UTF8.self) else { throw Failure.unsupported }

    return Snapshot(destination: destination, identity: identity, bytes: bytes, text: text)
  }

  private static func openFile(at url: URL) throws -> (URL, FileHandle, stat) {
    guard url.isFileURL else { throw Failure.unsupported }

    let destination = url.resolvingSymlinksInPath()
    guard !isNonTextType(url), !isNonTextType(destination),
          try status(at: destination).st_mode & S_IFMT == S_IFREG else { throw Failure.unsupported }

    let descriptor = open(destination.path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw ioFailure() }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    let status = try status(of: handle)
    guard status.st_mode & S_IFMT == S_IFREG else { throw Failure.unsupported }

    return (destination, handle, status)
  }

  private static func isNonTextType(_ url: URL) -> Bool {
    guard let type = UTType(filenameExtension: url.pathExtension) else { return false }

    return [.image, .audiovisualContent, .archive, .database, .pdf, .rtf].contains { type.conforms(to: $0) }
      || (type.conforms(to: .executable) && !type.conforms(to: .text))
  }

  private static func hasTextBytes(_ bytes: Data) -> Bool {
    !bytes.contains { $0 < 32 && $0 != 9 && $0 != 10 && $0 != 12 && $0 != 13 }
  }

  private static func requireWritable(_ url: URL) throws {
    let manager = FileManager.default
    guard manager.isWritableFile(atPath: url.path),
          manager.isWritableFile(atPath: url.deletingLastPathComponent().path) else { throw Failure.readOnly }
  }

  private static func status(of handle: FileHandle) throws -> stat {
    var status = stat()
    guard fstat(handle.fileDescriptor, &status) == 0 else { throw ioFailure() }

    return status
  }

  private static func status(at url: URL) throws -> stat {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw ioFailure() }

    return status
  }

  private static func ioFailure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
