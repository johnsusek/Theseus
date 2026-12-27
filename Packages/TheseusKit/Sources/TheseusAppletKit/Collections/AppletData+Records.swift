import Foundation
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// What the kit learned of a collection's record type the first time a view read it.
struct RecordCollection {
  let type: ObjectIdentifier
  /// The JSON object `Record()` encodes to, which each record file is laid over.
  let defaults: [String: Any]
  /// The keys the type has, which a write replaces.
  let keys: Set<String>
  let report: @MainActor (AppletData) -> AppletLoadReport.Collection
  /// The records sorted by id, and the count of changes they were made at.
  var sorted: (changes: Int, records: Any)?
  /// The JSON of each sorted record's file as queries compare it, and the count of changes it was read at.
  var fields: (changes: Int, values: [[String: RecordValue]])?
}

@_spi(Host)
extension AppletData {
  /// The collection's records that decode, sorted by id.
  public func records<Record: AppletRecord>(_ collection: String, as type: Record.Type) -> [Record] {
    // The cached array reads neither, so views would otherwise stop following the files.
    _ = files
    _ = edits

    guard let shape = shape(of: collection, as: type) else { return [] }
    if let sorted = shape.sorted, sorted.changes == changes, let records = sorted.records as? [Record] { return records }

    let prefix = collection + "/"
    let names = Set(files.keys.filter { $0.hasPrefix(prefix) }).union(edits.keys.filter { $0.hasPrefix(prefix) })
    let records = names.compactMap { name -> Record? in
      guard case .success(let record) = recordFile(name, shape: shape, as: type)?.record else { return nil }

      return record
    }.sorted { $0.id < $1.id }

    collections[collection]?.sorted = (changes, records)
    return records
  }

  /// The record with `id`, or `Record()` with that id when it is missing or does not decode.
  public func record<Record: AppletRecord>(_ id: String, in collection: String, as type: Record.Type) -> Record {
    var blank = Record()
    blank.id = id

    guard let shape = shape(of: collection, as: type), case .success(let record) = recordFile("\(collection)/\(id).json", shape: shape, as: type)?.record else { return blank }

    return record
  }

  /// Writes the record with a new id when its id is empty, and returns the id.
  public func insertRecord<Record: AppletRecord>(_ record: Record, in collection: String) -> String {
    var record = record

    if record.id.isEmpty {
      var time = max(Int(Date.now.timeIntervalSince1970 * 1000), lastIdTime + 1)

      repeat {
        record.id = RecordCoding.id(milliseconds: time, random: Int.random(in: 0..<36))
        lastIdTime = time
        time += 1
      } while files["\(collection)/\(record.id).json"] != nil || edits["\(collection)/\(record.id).json"] != nil
    }

    setRecord(record, in: collection)
    return record.id
  }

  /// Writes the record over its file as it was, unless that file does not decode.
  public func setRecord<Record: AppletRecord>(_ record: Record, in collection: String) {
    guard let host, let shape = shape(of: collection, as: Record.self) else { return }
    guard RecordCoding.isName(record.id) else { return host.log("\(collection): \"\(record.id)\" is not a record id: lowercase letters, digits, - and _, at most 64 characters.") }

    let name = "\(collection)/\(record.id).json"
    let validate = validator(name, shape: shape, as: Record.self)
    guard canReplace(name, validate: validate) else { return }

    do {
      stage(try RecordCoding.encode(record, over: current(name), keys: shape.keys), name, validate: validate, host: host)
    } catch {
      host.log("\(name) not written: \(error)")
    }
  }

  /// Removes the record's file, unless it does not decode.
  public func removeRecord<Record: AppletRecord>(_ id: String, from collection: String, as type: Record.Type) {
    let name = "\(collection)/\(id).json"
    guard let host, let shape = shape(of: collection, as: type), RecordCoding.isName(id), current(name) != nil else { return }

    let validate = validator(name, shape: shape, as: type)
    guard canReplace(name, validate: validate) else { return }

    stage(nil, name, validate: validate, host: host)
  }

  /// The report of every collection a view has read since the build loaded.
  public func loadReport() -> AppletLoadReport {
    AppletLoadReport(collections: collections.keys.sorted().compactMap { collections[$0]?.report(self) })
  }

  /// A second after the files settle, logs each collection's report that the console has not shown since the build loaded, or whose
  /// undecodable records or unknown keys changed since.
  func checkReports() {
    guard host != nil, !collections.isEmpty, reportCheck == nil else { return }

    reportCheck = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(1))
      } catch {
        return
      }

      guard let self else { return }

      reportCheck = nil

      for report in loadReport().collections {
        let logged = loggedReports[report.name]
        guard logged == nil || logged?.undecodableCount != report.undecodableCount || logged?.undecodable != report.undecodable || logged?.unknownKeys != report.unknownKeys else { continue }

        loggedReports[report.name] = report
        host?.log(report.summary)
      }
    }
  }

  /// The collection's record type as the kit knows it, learned from `type` on first read. Nil, logged once, for a name that cannot be
  /// a collection's or a type whose `init()` does not encode to a JSON object.
  private func shape<Record: AppletRecord>(of collection: String, as type: Record.Type) -> RecordCollection? {
    if let shape = collections[collection], shape.type == ObjectIdentifier(type) { return shape }
    guard !refusedCollections.contains(collection) else { return nil }
    guard RecordCoding.isName(collection) else {
      refusedCollections.insert(collection)
      host?.log("\"\(collection)\" is not a collection name: lowercase letters, digits, - and _, at most 64 characters.")
      return nil
    }

    let defaults: [String: Any]

    do {
      defaults = try RecordCoding.defaults(of: type)
    } catch {
      refusedCollections.insert(collection)
      host?.log("\(collection) shows nothing because \(Record.self)() does not encode to a JSON object: \(error)")
      return nil
    }

    let shape = RecordCollection(type: ObjectIdentifier(type), defaults: defaults, keys: RecordCoding.keys(of: Record(), defaults: defaults), report: { data in
      data.report(collection, as: type)
    })

    collections[collection] = shape
    checkReports()
    return shape
  }

  /// The record file `name` with any unsaved edit, read once until it changes; nil when it is missing or being removed.
  private func recordFile<Record: AppletRecord>(_ name: String, shape: RecordCollection, as type: Record.Type) -> RecordFile<Record>? {
    guard let data = current(name) else { return nil }

    return recordFile(name, data: data, pending: edits[name] != nil, shape: shape, as: type)
  }

  private func recordFile<Record: AppletRecord>(_ name: String, data: Data, pending: Bool, shape: RecordCollection, as type: Record.Type) -> RecordFile<Record> {
    let id = String(name.split(separator: "/").last?.dropLast(5) ?? "")
    let read: () -> RecordFile<Record> = { RecordCoding.read(data, id: id, defaults: shape.defaults, keys: shape.keys) }

    do {
      return try decode(RecordFile<Record>.self, name: name, data: data, pending: pending, make: read)
    } catch {
      return read()
    }
  }

  /// Checks that the record file on disk decodes before it is written over or removed.
  private func validator<Record: AppletRecord>(_ name: String, shape: RecordCollection, as type: Record.Type) -> (Data) throws -> Void {
    { [weak self] data in _ = try self?.recordFile(name, data: data, pending: false, shape: shape, as: type).record.get() }
  }

  private func report<Record: AppletRecord>(_ collection: String, as type: Record.Type) -> AppletLoadReport.Collection {
    let prefix = collection + "/"
    var records = 0
    var undecodable: [AppletLoadReport.Failure] = []
    var unknownKeys: [String: Int] = [:]

    if let failure = failures[collection] { undecodable.append(AppletLoadReport.Failure(path: collection, reason: failure)) }

    for name in Set(files.keys).union(failures.keys).filter({ $0.hasPrefix(prefix) }).sorted() {
      guard let shape = collections[collection], let data = files[name] else {
        undecodable.append(AppletLoadReport.Failure(path: name, reason: failures[name] ?? "not read"))
        continue
      }

      let file = recordFile(name, data: data, pending: false, shape: shape, as: type)

      switch file.record {
      case .success: records += 1
      case .failure(let error): undecodable.append(AppletLoadReport.Failure(path: name, reason: RecordCoding.reason(error)))
      }

      for key in file.unknownKeys { unknownKeys[key, default: 0] += 1 }
    }

    return AppletLoadReport.Collection(name: collection, records: records, undecodable: Array(undecodable.prefix(10)), undecodableCount: undecodable.count, unknownKeys: unknownKeys)
  }
}
