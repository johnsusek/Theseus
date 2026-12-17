import Foundation

/// A file or folder's number on its volume, which an item later put at the same path does not share. Moves within the volume,
/// such as to the Trash and back, keep it.
public struct ItemIdentity: Equatable, Sendable {
  let volume: Int
  let file: Int

  /// Nil when nothing is at `url`.
  public init?(_ url: URL) {
    let attributes: [FileAttributeKey: Any]

    do {
      attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Item not identified \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    guard let volume = attributes[.systemNumber] as? Int, let file = attributes[.systemFileNumber] as? Int else { return nil }

    self.volume = volume
    self.file = file
  }
}
