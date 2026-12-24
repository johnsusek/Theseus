import Foundation

// TheseusCore and the applet kit both compile this file.

/// A file the person dropped on an applet, kept as a copy in its `attachments/` folder. Records hold its `path`.
public struct TheseusAttachment: Codable, Hashable, Sendable, Identifiable {
  /// Relative to the applet's folder, `attachments/<name>`.
  public var path: String
  /// The file's name.
  public var name: String
  /// When the file was copied in.
  public var added: Date
  /// The file's size in bytes.
  public var bytes: Int
  /// Theseus made a preview of it, so `AttachmentImage` can show it.
  public var isImage: Bool
  /// No record or data file holds `path` as a string.
  public var isUnused: Bool

  public var id: String { path }

  /// Makes an attachment from its parts.
  #if !SWIFT_PACKAGE
  @_spi(Host)
  #endif
  public init(path: String, name: String, added: Date, bytes: Int, isImage: Bool, isUnused: Bool) {
    self.path = path
    self.name = name
    self.added = added
    self.bytes = bytes
    self.isImage = isImage
    self.isUnused = isUnused
  }
}
