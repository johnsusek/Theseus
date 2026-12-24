import Foundation
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// What a `RecordBrowser`'s sidebar row shows: every record, the records of one group value, or the unused attachments.
@_spi(Host)
public enum RecordScope: Hashable, Sendable {
  case all
  case group(String)
  case newFiles
}

/// One value of the group key and how many records hold it.
@_spi(Host)
public struct RecordGroup: Hashable, Sendable {
  public var name: String
  public var count: Int

  public init(name: String, count: Int) {
    self.name = name
    self.count = count
  }
}

/// The record browser's choices as plain functions: groups, the rows a scope, search and order leave, and sample records.
@_spi(Host)
public enum RecordBrowsing {
  /// The start of a sample record's id.
  public static let samplePrefix = "sample-"

  /// Each value of `key` with its count, in Finder's name order, the empty value last.
  public static func groups<Record>(_ records: [Record], by key: KeyPath<Record, String>) -> [RecordGroup] {
    let counts = Dictionary(grouping: records) { $0[keyPath: key] }.mapValues(\.count)

    return counts.map { RecordGroup(name: $0.key, count: $0.value) }.sorted { first, second in
      guard first.name.isEmpty == second.name.isEmpty else { return !first.name.isEmpty }

      return first.name.localizedStandardCompare(second.name) == .orderedAscending
    }
  }

  /// The records `scope` holds that match `search` in the title or a text or attachment column, in `order`, then by id.
  public static func rows<Record>(_ records: [Record], scope: RecordScope, group: KeyPath<Record, String>?, search: String, title: KeyPath<Record, String>, columns: [Column<Record>], order: [RecordOrder<Record>]) -> [Record] {
    let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
    let found = records.filter { record in
      switch scope {
      case .all: break
      case .newFiles: return false
      case .group(let name): guard let group, record[keyPath: group] == name else { return false }
      }

      guard !terms.isEmpty else { return true }

      let text = [record[keyPath: title]] + columns.flatMap { $0.field.searchText(of: record) }
      return terms.allSatisfy { term in text.contains { $0.localizedStandardContains(term) } }
    }

    return found.sorted { first, second in
      for comparator in order {
        let result = comparator.compare(first, second)

        if result != .orderedSame { return result == .orderedAscending }
      }

      return first.id < second.id
    }
  }

  /// The ids of the records Claude made as samples, which start `sample-`.
  public static func samples<Record: AppletRecord>(_ records: [Record]) -> [String] { records.map(\.id).filter { $0.hasPrefix(samplePrefix) } }

  /// The attachments no record or data file holds.
  public static func unused(_ attachments: [TheseusAttachment]) -> [TheseusAttachment] { attachments.filter(\.isUnused) }
}
