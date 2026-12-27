import Foundation

/// The records a query read at once, and where the next ones start.
public struct RecordPage<Record: AppletRecord>: Sendable {
  /// The records, by id or in the query's order.
  public let records: [Record]
  /// What to pass as `after` for the next page, nil on the last one and for a sorted query.
  public let nextCursor: String?
}

@_spi(Host)
extension AppletData {
  /// The records of the collection that match `query`, from the one after `cursor` on.
  public func page<Record: AppletRecord>(_ query: RecordQuery, after cursor: String? = nil, in collection: String, as type: Record.Type) -> RecordPage<Record> {
    let records = records(collection, as: type)

    if let problem = query.problem ?? (query.order != nil && cursor != nil ? "a sorted query has no next page" : nil) {
      if refusedQueries.insert("\(collection) \(problem)").inserted { host?.log("\(collection) shows nothing because \(problem).") }

      return RecordPage(records: [], nextCursor: nil)
    }

    let matches = zip(records, fields(of: records, in: collection)).lazy.filter { query.matches($1) }

    if let order = query.order {
      let sorted = matches.compactMap { record, fields in fields[order.field].map { (record: record, key: $0) } }.sorted { left, right in
        guard left.key != right.key, left.key < right.key || right.key < left.key else { return left.record.id < right.record.id }

        return (left.key < right.key) != order.descending
      }

      return RecordPage(records: sorted.prefix(query.limit).map(\.record), nextCursor: nil)
    }

    // One record past the limit tells whether another page follows.
    let found = Array(matches.map { $0.0 }.filter { record in cursor.map { record.id > $0 } ?? true }.prefix(query.limit + 1))
    let page = Array(found.prefix(query.limit))

    return RecordPage(records: page, nextCursor: found.count > page.count ? page.last?.id : nil)
  }

  /// The JSON of each record's file with any unsaved edit, in the order of `records`, read again only after a change.
  private func fields<Record: AppletRecord>(of records: [Record], in collection: String) -> [[String: RecordValue]] {
    if let fields = collections[collection]?.fields, fields.changes == changes { return fields.values }

    let values = records.map { fields(of: $0.id, in: collection) }

    collections[collection]?.fields = (changes, values)
    return values
  }

  private func fields(of id: String, in collection: String) -> [String: RecordValue] {
    let name = "\(collection)/\(id).json"
    guard let data = current(name) else { return [:] }

    do {
      return try decode([String: RecordValue].self, name: name, data: data, pending: edits[name] != nil) {
        var fields = try RecordCoding.object(data).mapValues(RecordValue.init)

        // As in the record, the id is the file's name whatever the file says.
        fields["id"] = .string(id)
        return fields
      }
    } catch {
      host?.log("\(name) could not be read for a query: \(error)")
      return [:]
    }
  }
}
