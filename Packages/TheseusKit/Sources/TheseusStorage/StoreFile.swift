import Foundation

/// A file holding one encoded value. It keeps no state, so any number of readers and writers can share one.
public struct StoreFile<Value: Codable>: Sendable {
  /// How the value is encoded on disk.
  public enum Format: Sendable {
    /// Sorted, pretty-printed JSON, with dates as JSONEncoder's default number.
    case json
    /// Sorted, pretty-printed JSON with ISO 8601 dates.
    case jsonISO8601
    /// Unsorted JSON on one line, with dates as JSONEncoder's default number, for a large file rewritten often, where sorting and
    /// indenting cost more than a person reading it gains.
    case compactJSON
    /// A binary property list.
    case binaryPropertyList
  }

  /// The file's location.
  public let url: URL
  public let format: Format

  /// The file at `url`, encoded in `format`.
  public init(_ url: URL, format: Format = .json) {
    self.url = url
    self.format = format
  }

  /// Nil when the file does not exist. Throws when it exists and does not read or decode.
  public func read() throws -> Value? {
    let data: Data

    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }

    switch format {
    case .json, .jsonISO8601, .compactJSON:
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = format == .jsonISO8601 ? .iso8601 : .deferredToDate
      return try decoder.decode(Value.self, from: data)
    case .binaryPropertyList:
      return try PropertyListDecoder().decode(Value.self, from: data)
    }
  }

  /// Makes the folder and replaces the file atomically.
  public func write(_ value: Value) throws {
    let data: Data

    switch format {
    case .json, .jsonISO8601, .compactJSON:
      let encoder = JSONEncoder()
      encoder.outputFormatting = format == .compactJSON ? [] : [.prettyPrinted, .sortedKeys]
      encoder.dateEncodingStrategy = format == .jsonISO8601 ? .iso8601 : .deferredToDate
      data = try encoder.encode(value)
    case .binaryPropertyList:
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      data = try encoder.encode(value)
    }

    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
  }
}
