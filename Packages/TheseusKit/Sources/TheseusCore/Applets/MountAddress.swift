import Foundation

/// A Viewer tab or sidebar list of an applet: `mount://<applet id>/<mount id>`. An empty mount id names the applet's first
/// Viewer tab, which is what the Artifacts list and `show_applet` open.
public struct MountAddress: Hashable, Sendable {
  /// The URL scheme of applet mounts.
  public static let scheme = "mount"

  /// The applet's id, as `LocalArtifact.id(for:)` makes it.
  public let applet: String
  /// The mount's id, empty for the applet's first Viewer tab.
  public let mount: String

  /// Makes the address of `mount` in the applet with id `applet`.
  public init(applet: String, mount: String = "") {
    self.applet = applet
    self.mount = mount
  }

  /// Parses a `mount://` address; nil when the scheme differs, the host is not hex or the path has more than one part.
  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let applet = components.host, !applet.isEmpty,
          applet.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }

    let path = components.percentEncodedPath
    guard path.hasPrefix("/"), !path.dropFirst().contains("/"), let mount = String(path.dropFirst()).removingPercentEncoding else { return nil }

    self.init(applet: applet, mount: mount)
  }

  /// The address as a URL, with the mount id percent-encoded.
  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    return URL(string: "\(Self.scheme)://\(applet)/\(mount.addingPercentEncoding(withAllowedCharacters: unreserved) ?? mount)")!
  }
}
