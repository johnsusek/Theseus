import Foundation
import UniformTypeIdentifiers

// TheseusCore and the applet kit both compile this file, so Theseus sends a file as the type the applet reads.

/// A copy of a file the user picked or dropped, which Theseus does not keep.
public struct PickedFile: Codable, Sendable {
  /// The file's name with its extension.
  public let name: String
  /// The file's bytes.
  public let data: Data
  private let typeIdentifier: String

  /// The file's type, `.data` when this Mac does not know it.
  public var type: UTType { UTType(typeIdentifier) ?? .data }

  /// Makes a file from its parts.
  public init(name: String, type: UTType, data: Data) {
    self.name = name
    self.data = data
    typeIdentifier = type.identifier
  }
}

/// Files travel as a property list, which holds their bytes as they are.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
extension PickedFile {
  @concurrent public static func encode(_ files: [PickedFile]) async throws -> Data {
    let encoder = PropertyListEncoder()
    encoder.outputFormat = .binary
    return try encoder.encode(files)
  }

  @concurrent public static func decode(_ data: Data) async throws -> [PickedFile] { try PropertyListDecoder().decode([PickedFile].self, from: data) }
}
