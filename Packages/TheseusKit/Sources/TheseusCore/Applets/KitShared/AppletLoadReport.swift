// TheseusCore and the applet kit both compile this file; the kit shows it only to its host. In the package the kit is a module
// apart from TheseusCore, so the inits it calls are spelled out there.

/// What the kit found in the record files of the collections the applet's views have read so far.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public struct AppletLoadReport: Codable, Equatable, Sendable {
  /// A record file that did not decode.
  public struct Failure: Codable, Equatable, Sendable {
    /// The record's data name, such as `items/abc.json`.
    public var path: String
    /// The decoding error's description.
    public var reason: String

    #if SWIFT_PACKAGE
    package init(path: String, reason: String) {
      self.path = path
      self.reason = reason
    }
    #endif
  }

  /// What the kit found in one collection.
  public struct Collection: Codable, Equatable, Sendable {
    /// The collection's name.
    public var name: String
    /// The records that decode.
    public var records: Int
    /// The first ten records that do not decode, by path, and how many there are in all.
    public var undecodable: [Failure]
    /// How many records do not decode, including those past the first ten.
    public var undecodableCount: Int
    /// The keys records carry that the record type does not have, with how many records carry each.
    public var unknownKeys: [String: Int]

    #if SWIFT_PACKAGE
    package init(name: String, records: Int, undecodable: [Failure], undecodableCount: Int, unknownKeys: [String: Int]) {
      self.name = name
      self.records = records
      self.undecodable = undecodable
      self.undecodableCount = undecodableCount
      self.unknownKeys = unknownKeys
    }
    #endif

    /// One line for the applet's console.
    public var summary: String {
      var line = "\(name): \(records) \(records == 1 ? "record" : "records")"

      if undecodableCount > 0 {
        line += "; \(undecodableCount) not shown because they do not decode: " + undecodable.map { "\($0.path) (\($0.reason))" }.joined(separator: ", ")
      }

      if !unknownKeys.isEmpty {
        line += "; keys the record type does not have: " + unknownKeys.sorted { $0.key < $1.key }.map { "\($0.key) in \($0.value)" }.joined(separator: ", ")
      }

      return line
    }
  }

  /// Each collection the views have read.
  public var collections: [Collection]

  #if SWIFT_PACKAGE
  package init(collections: [Collection]) {
    self.collections = collections
  }
  #endif
}
