import Foundation

/// A Viewer tab, sidebar list or app window as a build declares it. A window has no symbol. TheseusCore and the extension kit both
/// compile this file; the kit shows it only to its host.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public struct Mount: Codable, Hashable, Sendable {
  public var id: String
  public var title: String
  public var systemImage: String

  public init(id: String, title: String, systemImage: String) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
  }
}
