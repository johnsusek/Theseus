import Foundation

/// Which of the CLI's sessions a workspace lists, so two processes that share the projects folder each list their own and none lists a
/// session twice.
public struct SessionScope: Sendable {
  /// Whether a session run in this working directory is listed.
  public let includes: @Sendable (URL) -> Bool
  /// Whether a folder of the projects folder, by its name, can hold a listed session. The folders it rules out are never read.
  public let searches: @Sendable (String) -> Bool

  public init(includes: @escaping @Sendable (URL) -> Bool, searches: @escaping @Sendable (String) -> Bool) {
    self.includes = includes
    self.searches = searches
  }

  public static let everything = SessionScope(includes: { _ in true }, searches: { _ in true })
}

extension ClaudePaths {
  /// The name of the projects folder's folder for sessions run in `path`: every UTF-16 unit but an ASCII letter or digit becomes a
  /// hyphen, as the CLI names it. The CLI cuts a name longer than 200 characters and adds a hash, which leaves its start as it is.
  public static func projectFolderName(for path: String) -> String {
    String(decoding: path.utf16.map { unit in (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit) ? unit : 45 }, as: UTF16.self)
  }
}
