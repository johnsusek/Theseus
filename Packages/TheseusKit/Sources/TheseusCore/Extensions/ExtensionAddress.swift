import Foundation

/// A Viewer tab or sidebar list inside a project or app-wide extension folder.
public struct ExtensionAddress: Hashable, Sendable {
  public static let scheme = "extension"

  public enum Scope: String, Sendable { case project, app }

  public let scope: Scope
  public let id: String
  public let tab: String

  public init(scope: Scope, id: String, tab: String) {
    self.scope = scope
    self.id = id
    self.tab = tab
  }

  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme,
          let scope = components.host.flatMap(Scope.init(rawValue:)) else { return nil }

    let path = components.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    guard path.count == 2, let id = path[0].removingPercentEncoding, !id.isEmpty,
          !id.contains("/"), id != ".", id != "..",
          let tab = path[1].removingPercentEncoding else { return nil }

    self.init(scope: scope, id: id, tab: tab)
  }

  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let folder = id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id
    let page = tab.addingPercentEncoding(withAllowedCharacters: unreserved) ?? tab

    return URL(string: "\(Self.scheme)://\(scope.rawValue)/\(folder)/\(page)")!
  }
}
