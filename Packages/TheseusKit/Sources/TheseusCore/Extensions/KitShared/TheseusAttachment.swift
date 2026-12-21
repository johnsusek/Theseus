import Foundation

/// A file the person dropped on an app, kept as a copy in its `attachments/` folder. Records hold its `path`.
public struct TheseusAttachment: Codable, Hashable, Sendable, Identifiable {
  /// Relative to the app's folder, `attachments/<name>`.
  public var path: String
  public var name: String
  public var added: Date
  public var bytes: Int
  /// Theseus made a preview of it, so `AttachmentImage` can show it.
  public var isImage: Bool
  /// No record or data file holds `path` as a string.
  public var isUnused: Bool

  public var id: String { path }

  @_spi(Host) public init(path: String, name: String, added: Date, bytes: Int, isImage: Bool, isUnused: Bool) {
    self.path = path
    self.name = name
    self.added = added
    self.bytes = bytes
    self.isImage = isImage
    self.isUnused = isUnused
  }
}

extension TheseusContext {
  /// The app's attachments, newest first. Dropping files on any of the app's windows adds them. An artifact shown in Theseus has none.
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
extension ExtensionData {
  /// Takes the attachments Theseus sent; an unchanged list leaves the views alone.
  public func setAttachments(_ list: [TheseusAttachment]) {
    guard list != attachments else { return }

    attachments = list
  }
}
