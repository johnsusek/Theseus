import Foundation

/// A Viewer tab or sidebar list of an applet: `mount://<applet id>/<mount id>`. An empty mount id names the applet's first
/// Viewer tab, which is what the Artifacts list and `show_applet` open.
public struct MountAddress: Hashable, Sendable {
  public static let scheme = "mount"

  /// The applet's id, as `LocalArtifact.id(for:)` makes it.
  public let applet: String
  public let mount: String

  public init(applet: String, mount: String = "") {
    self.applet = applet
    self.mount = mount
  }

  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let applet = components.host, !applet.isEmpty,
          applet.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }

    let path = components.percentEncodedPath
    guard path.hasPrefix("/"), !path.dropFirst().contains("/"), let mount = String(path.dropFirst()).removingPercentEncoding else { return nil }

    self.init(applet: applet, mount: mount)
  }

  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    return URL(string: "\(Self.scheme)://\(applet)/\(mount.addingPercentEncoding(withAllowedCharacters: unreserved) ?? mount)")!
  }
}
