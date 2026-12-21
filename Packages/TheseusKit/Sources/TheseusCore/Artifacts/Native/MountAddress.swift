import Foundation

/// A Viewer tab or sidebar list of a native artifact: `mount://<artifact id>/<mount id>`. An empty mount id names the artifact's first
/// Viewer tab, which is what the Artifacts list and `show_artifact` open.
public struct MountAddress: Hashable, Sendable {
  public static let scheme = "mount"

  /// The artifact's id, as `LocalArtifact.id(for:)` makes it.
  public let artifact: String
  public let mount: String

  public init(artifact: String, mount: String = "") {
    self.artifact = artifact
    self.mount = mount
  }

  public init?(_ address: String) {
    guard let components = URLComponents(string: address), components.scheme == Self.scheme, let artifact = components.host, !artifact.isEmpty,
          artifact.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }

    let path = components.percentEncodedPath
    guard path.hasPrefix("/"), !path.dropFirst().contains("/"), let mount = String(path.dropFirst()).removingPercentEncoding else { return nil }

    self.init(artifact: artifact, mount: mount)
  }

  public var url: URL {
    let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    return URL(string: "\(Self.scheme)://\(artifact)/\(mount.addingPercentEncoding(withAllowedCharacters: unreserved) ?? mount)")!
  }
}
