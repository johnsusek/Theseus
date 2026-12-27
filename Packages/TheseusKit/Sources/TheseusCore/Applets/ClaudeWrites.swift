import Foundation

/// The applet sources Claude's sessions wrote since launch, which show that an applet is Claude's work and not someone else's.
public struct ClaudeWrites: Sendable {
  /// The hash of each source as Claude last left it, by real path.
  private var hashes: [String: String] = [:]

  public init() {}

  /// Notes a file a session saved. An edit counts only for a file Claude wrote before, since it keeps the rest of what was there.
  public mutating func note(_ file: URL, isWhole: Bool) {
    let path = Library.Item.canonicalFolder(file).path
    guard file.pathExtension == "swift" || file.lastPathComponent == Library.Item.appletManifest, isWhole || hashes[path] != nil else { return }

    do {
      hashes[path] = Library.Item.hash(try Data(contentsOf: file))
    } catch {
      hashes[path] = nil
      log.error("Claude's save of \(path, privacy: .private) not read: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Whether Claude wrote every one of `sources`, the hashes of the applet in `folder`, as they are.
  public func cover(_ sources: [String: String], in folder: URL) -> Bool {
    let root = Library.Item.canonicalFolder(folder).path
    return sources.allSatisfy { hashes["\(root)/\($0.key)"] == $0.value }
  }
}
