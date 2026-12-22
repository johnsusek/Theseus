import Foundation
#if SWIFT_PACKAGE
import TheseusCore
#endif

extension TheseusContext {
  /// The applet's attachments, newest first. Dropping files on any of the applet's windows adds them. An applet shown in Theseus has none.
  public var attachments: [TheseusAttachment] { data.attachments }

  /// Moves an attachment, named by its path, to the Trash. Records that hold the path keep it.
  public func trash(attachment path: String) { perform(.trashAttachment(path)) }

  /// JPEG data of the attachment, at most `size` pixels on the long edge.
  func thumbnail(of path: String, size: Int) async throws -> Data {
    guard let host else { throw ContextFailure(message: "This view is not running in Theseus.") }

    return try JSONDecoder().decode(Data.self, from: try await host.request(.thumbnail(path: path, size: size)))
  }
}

@_spi(Host)
extension AppletData {
  /// Takes the attachments Theseus sent; an unchanged list leaves the views alone.
  public func setAttachments(_ list: [TheseusAttachment]) {
    guard list != attachments else { return }

    attachments = list
  }
}
