import Foundation

/// The address of a mod pane's Viewer tab, `mod://<plugin>/<pane id>`.
public struct ModAddress: Equatable, Sendable {
  public static let scheme = "mod"

  public var plugin: String
  public var pane: String

  public init(plugin: String, pane: String) {
    self.plugin = plugin
    self.pane = pane
  }

  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let plugin = components.percentEncodedHost?.removingPercentEncoding else { return nil }

    let pane = String(components.path.dropFirst()).removingPercentEncoding ?? ""
    guard !pane.isEmpty else { return nil }

    self.plugin = plugin
    self.pane = pane
  }

  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let host = plugin.addingPercentEncoding(withAllowedCharacters: unreserved) ?? plugin
    let path = pane.addingPercentEncoding(withAllowedCharacters: unreserved) ?? pane

    return URL(string: "\(Self.scheme)://\(host)/\(path)")!
  }
}
