import Darwin
import Foundation
import Observation
import UniformTypeIdentifiers

/// A Viewer edit and the exact version of the file it was based on. Every editor that has the file open shares it and follows its
/// text, unsaved state and conflict through Observation.
@MainActor @Observable
public final class ViewerFileDraft {
  /// The draft and its revision at one moment, to tell later whether the editor still holds that same text.
  public struct DiscardCheck {
    private let draft: ViewerFileDraft
    private let revision: Int

    @MainActor init(_ draft: ViewerFileDraft) {
      self.draft = draft
      self.revision = draft.revision
    }

    /// Whether `current` is the same draft at the same revision.
    @MainActor public func matches(_ current: ViewerFileDraft?) -> Bool {
      current === draft && draft.revision == revision
    }
  }

  /// Why a file cannot be read or saved as a draft.
  public enum Failure: LocalizedError, Equatable {
    /// Not a regular text file in UTF-8, or larger than ``ViewerFileDraft/sizeLimit``.
    case unsupported
    /// The file or its folder cannot be written.
    case readOnly
    /// The file on disk is no longer the version the draft was based on.
    case changedOnDisk

    public var errorDescription: String? {
      switch self {
      case .unsupported: String(localized: .viewerEditorUnsupported)
      case .readOnly: String(localized: .viewerEditorReadOnly)
      case .changedOnDisk: String(localized: .viewerEditorChangedOnDisk)
      }
    }
  }

  struct RecoveryRequired: LocalizedError {
    let backup: URL

    var errorDescription: String? { String(localized: .viewerEditorRecoveryRequired(path: backup.path)) }
  }

  private struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ status: stat) {
      device = status.st_dev
      inode = status.st_ino
    }

    /// The file is still on its volume under some path, as it is after a move, and not after an atomic save replaced it.
    var exists: Bool {
      var fsid = fsid_t(val: (device, 0))
      var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      return fsgetpath(&buffer, buffer.count, &fsid, UInt64(inode)) >= 0
    }
  }

  private struct Snapshot {
    let destination: URL
    let identity: Identity
    let bytes: Data
    let text: String

    func matches(_ other: Snapshot) -> Bool { destination == other.destination && identity == other.identity && bytes == other.bytes }
  }

  private struct Held {
    weak var draft: ViewerFileDraft?
  }

  private static var held: [String: Held] = [:]
  private static let bom = Data([0xEF, 0xBB, 0xBF])
  private static let sampleLimit = 4096
  /// The largest file the editor takes, since it reads the whole file on the main thread. A larger one is unsupported, which the
  /// Viewer shows with Quick Look.
  public static let sizeLimit: off_t = 4 << 20
  /// The file the draft edits, as it was opened.
  public let url: URL
  /// The text in the editor, saved or not.
  public var text: String {
    didSet { revision += 1 }
  }
  /// Counts changes to `text`, so an editor can tell whether it shows the latest.
  public private(set) var revision = 0
  /// A check taken now, to match against the draft later.
  public var discardCheck: DiscardCheck { DiscardCheck(self) }
  /// The last save or disk read found a version on disk that the unsaved edits could not take in.
  public var hasConflict = false
  private var baseline: Snapshot {
    didSet { dirtyCheck = nil }
  }
  /// `isDirty` at a revision of the text, since every editor and tab asks after each keystroke and a large file compares slowly. Not
  /// followed, since `isDirty` writes it while an observer reads.
  @ObservationIgnored private var dirtyCheck: (revision: Int, isDirty: Bool)?

  /// Whether `text` differs, byte for byte, from the version on disk it was based on.
  public var isDirty: Bool {
    // Read first, so an observer also follows a save or a disk read, which change the baseline and not the text.
    let baseline = self.baseline

    if let dirtyCheck, dirtyCheck.revision == revision { return dirtyCheck.isDirty }

    // String equality ignores differences between canonically equivalent Unicode sequences. Saving must preserve the bytes.
    let isDirty = !text.utf8.elementsEqual(baseline.text.utf8)
    dirtyCheck = (revision, isDirty)
    return isDirty
  }
  /// Whether the file and its folder can be written.
  public var isWritable: Bool {
    let manager = FileManager.default
    let destination = baseline.destination

    return manager.isWritableFile(atPath: destination.path) && manager.isWritableFile(atPath: destination.deletingLastPathComponent().path)
  }

  /// Reads the file at `url`. Throws ``Failure/unsupported`` for a file that is not text or is too large.
  public init(contentsOf url: URL) throws {
    let snapshot = try Self.snapshot(at: url)

    self.url = url
    baseline = snapshot
    text = snapshot.text
  }

  /// The one draft for the file at `url`, shared by every editor that has it open. A draft without edits first reads the disk again.
  public static func shared(at url: URL) throws -> ViewerFileDraft {
    let key = url.standardizedFileURL.path

    if let draft = held[key]?.draft {
      guard !draft.isDirty else { return draft }

      do {
        let current = try draft.currentSnapshot()
        if !draft.baseline.matches(current) { draft.accept(current, text: current.text) }
        draft.hasConflict = false
        return draft
      } catch {
        // The file can no longer be edited; a fresh read says why.
      }
    }

    let draft = try ViewerFileDraft(contentsOf: url)
    held = held.filter { $0.value.draft != nil }
    held[key] = Held(draft: draft)
    return draft
  }

  /// The drafts with unsaved edits to the file at `url` or to files inside it.
  public static func dirtyDrafts(under url: URL) -> [ViewerFileDraft] {
    let path = url.standardizedFileURL.path

    return held.values.compactMap(\.draft).filter { draft in
      let key = draft.url.standardizedFileURL.path
      return draft.isDirty && (key == path || key.hasPrefix(path + "/"))
    }
  }

  /// Saves the unsaved edits to the file at `url` or to files inside it, so a rename or move takes the edits with it. A draft the disk
  /// changed under is marked as in conflict.
  public static func saveDrafts(under url: URL) throws {
    for draft in dirtyDrafts(under: url) {
      do {
        try draft.save()
      } catch {
        if (error as? Failure) == .changedOnDisk { draft.hasConflict = true }

        throw error
      }
    }
  }

  /// Drops the unsaved edits.
  public func revert() {
    text = baseline.text
    hasConflict = false
  }

  /// Replaces the file only while it still matches the version loaded in the editor.
  public func save() throws {
    try save { handle, bytes in try handle.write(contentsOf: bytes) }
  }

  func save(writingHardLink write: (FileHandle, Data) throws -> Void) throws {
    guard isDirty else { return }

    let destination = baseline.destination
    guard FileManager.default.fileExists(atPath: destination.path) else { throw Failure.changedOnDisk }

    guard isWritable else { throw Failure.readOnly }

    let manager = FileManager.default
    let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
    var keepStaging = false
    defer {
      if !keepStaging {
        do { try manager.removeItem(at: staging) } catch { log.error("Staging folder not removed \(staging.path, privacy: .public): \(error.localizedDescription, privacy: .public)") }
      }
    }

    let replacement = staging.appending(path: "File")
    let bytes = baseline.bytes.starts(with: Self.bom) ? Self.bom + Data(text.utf8) : Data(text.utf8)
    guard Self.hasTextBytes(bytes) else { throw Failure.unsupported }

    try bytes.write(to: replacement, options: .withoutOverwriting)
    let replacementIdentity = Identity(try Self.status(at: replacement))

    // Check again after staging so time spent writing the replacement does not widen the race with another writer.
    let current = try currentSnapshot()
    guard baseline.matches(current) else { throw Failure.changedOnDisk }

    guard isWritable else { throw Failure.readOnly }

    // Replacing a file with other hard links would leave them with the old contents, so the edit is written into the same file.
    if try Self.status(at: destination).st_nlink > 1 {
      let backup = staging.appending(path: "Original")
      try current.bytes.write(to: backup, options: .withoutOverwriting)
      let handle = try FileHandle(forWritingTo: destination)
      defer {
        do { try handle.close() } catch { log.error("Could not close \(destination.path, privacy: .public): \(error.localizedDescription, privacy: .public)") }
      }
      var opened = stat()
      guard fstat(handle.fileDescriptor, &opened) == 0, Identity(opened) == current.identity,
            current.matches(try currentSnapshot()) else { throw Failure.changedOnDisk }

      do {
        try write(handle, bytes)
        try handle.truncate(atOffset: UInt64(bytes.count))
        try handle.synchronize()
      } catch {
        do {
          try handle.seek(toOffset: 0)
          try handle.write(contentsOf: current.bytes)
          try handle.truncate(atOffset: UInt64(current.bytes.count))
          try handle.synchronize()
        } catch let recoveryError {
          keepStaging = true
          log.error("Original bytes at \(backup.path, privacy: .public) could not be restored: \(recoveryError.localizedDescription, privacy: .public)")
          throw RecoveryRequired(backup: backup)
        }

        throw error
      }

      baseline = Snapshot(destination: destination, identity: current.identity, bytes: bytes, text: text)
      hasConflict = false
      return
    }

    _ = try manager.replaceItemAt(destination, withItemAt: replacement)
    let savedIdentity: Identity

    do {
      savedIdentity = Identity(try Self.status(at: destination))
    } catch {
      log.error("Could not read the saved file \(destination.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      savedIdentity = replacementIdentity
    }

    baseline = Snapshot(destination: destination, identity: savedIdentity, bytes: bytes, text: text)
    hasConflict = false
  }

  /// Takes a disk change into the draft, merging it with unsaved edits when the two touch different lines. False when the disk had
  /// not changed; throws ``Failure/changedOnDisk`` when the edits and the change cannot be merged.
  @discardableResult
  public func refreshFromDisk() async throws -> Bool {
    try await refreshFromDisk { base, ours, theirs in
      await Task.detached(priority: .userInitiated) { mergeText(base: base, ours: ours, theirs: theirs) }.value
    }
  }

  @discardableResult
  func refreshFromDisk(merging merge: (String, String, String) async -> String?) async throws -> Bool {
    while true {
      try Task.checkCancellation()
      let current = try currentSnapshot()

      if baseline.matches(current) {
        hasConflict = false
        return false
      }

      if !isDirty {
        accept(current, text: current.text)
        return true
      }

      // An atomic save replaces the inode. A move leaves the original inode elsewhere, and edits still belong to it.
      let replaced = current.identity != baseline.identity && baseline.identity.exists
      guard current.destination == baseline.destination, !replaced else { throw Failure.changedOnDisk }

      let base = baseline
      let revision = self.revision
      let merged = await merge(base.text, text, current.text)
      try Task.checkCancellation()
      guard revision == self.revision, baseline.matches(base) else { continue }
      guard try current.matches(currentSnapshot()), let merged else { throw Failure.changedOnDisk }

      accept(current, text: merged)
      return true
    }
  }

  private func accept(_ snapshot: Snapshot, text: String) {
    baseline = snapshot
    self.text = text
    hasConflict = false
  }

  /// A file this editor saved past `sizeLimit` stays editable here, so the limit grows to the last version it holds.
  private func currentSnapshot() throws -> Snapshot {
    do {
      return try Self.snapshot(at: url, sizeLimit: max(Self.sizeLimit, off_t(baseline.bytes.count)))
    } catch Failure.unsupported {
      throw Failure.changedOnDisk
    } catch let failure as POSIXError where [.ENOENT, .ENOTDIR, .ELOOP].contains(failure.code) {
      throw Failure.changedOnDisk
    }
  }

  private static func snapshot(at url: URL, sizeLimit limit: off_t = sizeLimit) throws -> Snapshot {
    let (destination, handle, before) = try openFile(at: url)
    guard before.st_size <= limit else { throw Failure.unsupported }

    var bytes = try handle.read(upToCount: sampleLimit) ?? Data()
    guard hasTextBytes(bytes) else { throw Failure.unsupported }

    if let remainder = try handle.readToEnd() { bytes.append(remainder) }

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
