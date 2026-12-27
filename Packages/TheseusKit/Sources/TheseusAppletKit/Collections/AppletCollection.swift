import SwiftUI

/// A value kept as one JSON file in a collection, `<collection>/<id>.json`. The file's name is the record's id: the kit sets `id` from
/// it on every read. A field the file lacks takes its value from `init()`, so adding a field needs no change to the files.
///
/// ```swift
/// struct Item: AppletRecord {
///   var id = ""
///   var name = ""
///   var value = 0.0
/// }
/// ```
public protocol AppletRecord: Codable, Identifiable, Sendable where ID == String {
  /// The record's id, the name of its file without `.json`. An empty id on insert gets a new one.
  var id: String { get set }

  /// Makes a record with the default of every field, which a file that lacks a field reads.
  init()
}

/// The records of a collection, a folder in the `data` subfolder of the applet's folder with one JSON file per record, sorted by id.
/// An edit to a record file from outside, by Claude or anyone, updates every view that reads it. A record whose file does not decode
/// is not shown and never written over.
///
/// ```swift
/// @AppletCollection("items") private var items: [Item]
///
/// Button("Add") { $items.insert(Item()) }
/// ```
///
/// With a ``RecordQuery`` it reads only the records that match, in the query's order:
///
/// ```swift
/// @AppletCollection("items", query: .where("value", .gt, 10).order(by: "name")) private var valuable: [Item]
/// ```
@MainActor @propertyWrapper
public struct AppletCollection<Record: AppletRecord>: DynamicProperty {
  @Environment(\.theseus) private var theseus
  private let name: String
  private let query: RecordQuery?

  /// `name` is the collection's folder: lowercase letters, digits, `-` and `_`, at most 64 characters.
  public init(_ name: String) {
    self.name = name
    query = nil
  }

  /// The records of the collection `name` that match `query`, at most its limit.
  public init(_ name: String, query: RecordQuery) {
    self.name = name
    self.query = query
  }

  /// The collection's records that decode, with any unsaved edits: all of them sorted by id, or those the query reads.
  public var wrappedValue: [Record] { query.map { theseus.data.page($0, in: name, as: Record.self).records } ?? theseus.data.records(name, as: Record.self) }

  /// The changes you make to the collection, as `$items.insert(record)`, and its pages, as `$items.query(.limit(20))`.
  public var projectedValue: Records { Records(data: theseus.data, collection: name) }

  /// Changes to a collection, each written to its record's own file. Keys in a record's file that `Record` does not have are kept.
  @MainActor
  public struct Records {
    let data: AppletData
    let collection: String

    /// Makes the changes to `collection` in `data`.
    @_spi(Host) public init(data: AppletData, collection: String) {
      self.data = data
      self.collection = collection
    }

    /// Adds the record, or replaces the one with its id. An empty id gets a new one that sorts after the ids made before it. Returns
    /// the record's id.
    @discardableResult
    public func insert(_ record: Record) -> String { data.insertRecord(record, in: collection) }

    /// Writes the record over the one with its id.
    public func update(_ record: Record) { data.setRecord(record, in: collection) }

    /// Removes the record with `id`, deleting its file.
    public func remove(_ id: String) { data.removeRecord(id, from: collection, as: Record.self) }

    /// A page of the records that match `query`, whatever query the property itself has. Without an order they come by id, and the
    /// page's `nextCursor` passed as `after` reads the ones that follow. A view that calls this in its body follows the files.
    ///
    /// ```swift
    /// let page = $items.query(.where("value", .gt, 10).limit(20), after: cursor)
    /// ```
    public func query(_ query: RecordQuery, after cursor: String? = nil) -> RecordPage<Record> { data.page(query, after: cursor, in: collection, as: Record.self) }

    /// The record with `id` as a binding, for a field in a table or an inspector. A missing record reads as `Record()` with that id,
    /// and setting it writes the record.
    public func binding(for id: String) -> Binding<Record> {
      let data = data
      let collection = collection

      return Binding(get: { data.record(id, in: collection, as: Record.self) }, set: { record in
        var record = record
        record.id = id
        data.setRecord(record, in: collection)
      })
    }
  }
}
