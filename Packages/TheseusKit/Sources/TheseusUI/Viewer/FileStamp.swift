import Foundation

/// A file's identity, size and modification date, which a change to its content moves and a change to its attributes alone does not.
/// A link is stamped as the file it leads to, whose content is what a reader of the link gets.
struct FileStamp: Equatable, Sendable {
  let number: Int
  let size: Int
  let modified: Date

  /// Nil when the file is gone.
  init?(_ url: URL) {
    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
      guard let number = attributes[.systemFileNumber] as? Int, let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date else { return nil }

      self.number = number
      self.size = size
      self.modified = modified
    } catch {
      return nil
    }
  }
}
