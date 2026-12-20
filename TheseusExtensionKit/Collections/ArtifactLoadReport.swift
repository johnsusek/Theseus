import Foundation

/// What the kit found in the record files of the collections the artifact's views have read so far.
@_spi(Host)
public struct ArtifactLoadReport: Codable, Equatable, Sendable {
  public struct Failure: Codable, Equatable, Sendable {
    public var path: String
    public var reason: String
  }

  public struct Collection: Codable, Equatable, Sendable {
    public var name: String
    /// The records that decode.
    public var records: Int
    /// The first ten records that do not decode, by path, and how many there are in all.
    public var undecodable: [Failure]
    public var undecodableCount: Int
    /// The keys records carry that the record type does not have, with how many records carry each.
    public var unknownKeys: [String: Int]

    /// One line for the artifact's console.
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

  public var collections: [Collection]
}
