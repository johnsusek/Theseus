/// A Viewer tab as a build declares it. TheseusCore and the applet kit both compile this file; the kit shows it only to its host.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public struct Mount: Codable, Hashable, Sendable {
  /// The mount's id, unique within the applet.
  public var id: String
  /// The tab's title.
  public var title: String
  /// An SF Symbol name.
  public var systemImage: String

  /// Makes a mount from its parts.
  public init(id: String, title: String, systemImage: String) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
  }
}
