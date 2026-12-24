import Foundation

/// The address of a mod pane's Viewer tab, `mod://<plugin>/<pane id>`.
public struct ModAddress: Equatable, Sendable {
  /// The address's scheme.
  public static let scheme = "mod"

  /// The plugin that has the pane.
  public var plugin: String
  /// The pane's id within the plugin.
  public var pane: String

  public init(plugin: String, pane: String) {
    self.plugin = plugin
    self.pane = pane
  }

  /// Reads a `mod://` address. Nil for another scheme or an address with no pane.
  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let plugin = components.percentEncodedHost?.removingPercentEncoding else { return nil }

    let pane = String(components.path.dropFirst())
    guard !pane.isEmpty else { return nil }

    self.plugin = plugin
    self.pane = pane
  }

  /// The address, with the plugin and pane percent-encoded.
  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let host = plugin.addingPercentEncoding(withAllowedCharacters: unreserved) ?? plugin
    let path = pane.addingPercentEncoding(withAllowedCharacters: unreserved) ?? pane

    return URL(string: "\(Self.scheme)://\(host)/\(path)")!
  }
}
