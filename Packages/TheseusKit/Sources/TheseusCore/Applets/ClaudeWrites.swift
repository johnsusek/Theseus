import Foundation

/// The applet sources Claude's sessions wrote since launch, which show that an applet is Claude's work and not someone else's.
public struct ClaudeWrites: Sendable {
  /// The hash of each source as Claude last left it, by real path.
  private var hashes: [String: String] = [:]

  public init() {}

  /// Only a new file or an edit of the last verified bytes counts towards a first opening.
  public mutating func note(_ file: URL, original: Data?, result: Data) {
    let key = Library.Item.canonicalFolder(file).path
    let before = original.map(Library.Item.hash)

    guard hashes[key] == before else {
      hashes[key] = nil
      return
    }

    hashes[key] = Library.Item.hash(result)
  }

  /// Whether Claude wrote every one of `sources`, the hashes of the applet in `folder`, as they are.
  public func cover(_ sources: [String: String], in folder: URL) -> Bool {
    let root = Library.Item.canonicalFolder(folder).path
    return sources.allSatisfy { hashes["\(root)/\($0.key)"] == $0.value }
  }
}
