import Foundation

/// A record file as the kit read it: the record, or why it does not decode, and the keys it carries that the record type does not have.
@_spi(Host)
public struct RecordFile<Record: AppletRecord> {
  public var record: Result<Record, any Error>
  public var unknownKeys: [String]
}

/// How record files turn into records and back. Reading lays the file over the defaults of `Record()`; writing lays the record over
/// the file as it was, so a key the type does not know survives.
@_spi(Host)
public enum RecordCoding {
  /// Lowercase letters, digits, `-` and `_`, at most 64 characters: what collection names and record ids are made of.
  public static func isName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 64 && name.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2d || $0 == 0x5f }
  }

  /// The JSON object `Record()` encodes to.
  public static func defaults<Record: AppletRecord>(of type: Record.Type) throws -> [String: Any] { try object(JSONEncoder().encode(Record())) }

  /// The keys a write replaces: the stored properties of `record` and the keys it encodes to.
  public static func keys<Record: AppletRecord>(of record: Record, defaults: [String: Any]) -> Set<String> {
    Set(Mirror(reflecting: record).children.compactMap(\.label)).union(defaults.keys)
  }

  /// The record in `data` laid over `defaults`, with its id set to `id`; `keys` are the ones the type has.
  public static func read<Record: AppletRecord>(_ data: Data, id: String, defaults: [String: Any], keys: Set<String>) -> RecordFile<Record> {
    let held: [String: Any]

    do {
      held = try object(data)
    } catch {
      return RecordFile(record: .failure(error), unknownKeys: [])
    }

    let record = Result<Record, any Error> {
      var record = try JSONDecoder().decode(Record.self, from: JSONSerialization.data(withJSONObject: overlay(held, on: defaults)))
      record.id = id
      return record
    }

    return RecordFile(record: record, unknownKeys: held.keys.filter { !keys.contains($0) }.sorted())
  }

  /// `object` laid over `base` object by object and key by key, so a key `object` lacks keeps its value in `base`.
  public static func overlay(_ object: [String: Any], on base: [String: Any]) -> [String: Any] {
    base.merging(object) { old, new in
      guard let old = old as? [String: Any], let new = new as? [String: Any] else { return new }

      return overlay(new, on: old)
    }
  }

  /// The record's file: `record` encoded over the file as it was. Each of `keys` takes the record's value, or goes when the record
  /// encodes none, as a nil optional does; every other key in the file stays.
  public static func encode<Record: AppletRecord>(_ record: Record, over file: Data?, keys: Set<String>) throws -> Data {
    let encoded = try object(JSONEncoder().encode(record))
    var merged = try file.map(object) ?? [:]

    for key in keys.union(encoded.keys) { merged[key] = encoded[key] }

    return try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// An id for a record made at `milliseconds` since 1970: the time in base 36 over nine digits, so later ids sort after earlier
  /// ones, and one more digit from `random`.
  public static func id(milliseconds: Int, random: Int) -> String {
    let time = String(milliseconds, radix: 36)
    return String(repeating: "0", count: max(0, 9 - time.count)) + time + String(random % 36, radix: 36)
  }

  /// Why a record does not decode, in a few words that name the field.
  public static func reason(_ error: any Error) -> String {
    guard let error = error as? DecodingError else { return String(describing: error) }

    switch error {
    case .typeMismatch(let type, let context): return "expected \(type) at \(place(context.codingPath))"
    case .valueNotFound(let type, let context): return "expected \(type) at \(place(context.codingPath)), found null"
    case .keyNotFound(let key, let context): return "missing \(place(context.codingPath + [key]))"
    case .dataCorrupted(let context): return "\(place(context.codingPath)): \(context.debugDescription)"
    @unknown default: return String(describing: error)
    }
  }

  private static func place(_ path: [any CodingKey]) -> String { path.isEmpty ? "the record" : path.map(\.stringValue).joined(separator: ".") }

  private static func object(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw RecordFailure() }

    return object
  }
}

struct RecordFailure: Error, CustomStringConvertible {
  var description: String { "the file does not hold a JSON object" }
}
