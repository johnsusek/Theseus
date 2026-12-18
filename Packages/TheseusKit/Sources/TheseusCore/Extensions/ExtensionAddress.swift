import Foundation

/// The address of an extension's Viewer tab, `extension://<id>/<tab id>`, where the id is the extension's folder name.
public struct ExtensionAddress: Equatable, Sendable {
  public static let scheme = "extension"

  public var id: String
  public var tab: String

  public init(id: String, tab: String) {
    self.id = id
    self.tab = tab
  }

  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let id = components.percentEncodedHost?.removingPercentEncoding, !id.isEmpty else { return nil }

    self.id = id
    tab = String(components.path.dropFirst())
  }

  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let host = id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id
    let path = tab.addingPercentEncoding(withAllowedCharacters: unreserved) ?? tab

    return URL(string: "\(Self.scheme)://\(host)/\(path)")!
  }
}
