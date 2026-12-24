import Foundation

/// One column of a `RecordBrowser`: a field of the record, with a cell in the table and a field in the inspector. Text, numbers,
/// switches and dates are edited in place; attachment columns show the pictures their paths name.
///
/// ```swift
/// Column("Name", \.name)
/// Column("Value", \.value)
/// Column("Photos", attachments: \.photos)
/// ```
public struct Column<Record: AppletRecord>: Identifiable {
  /// What the column shows, and the record's field it reads and writes.
  enum Field: Hashable, @unchecked Sendable {
    case text(WritableKeyPath<Record, String>)
    case number(WritableKeyPath<Record, Double>)
    case integer(WritableKeyPath<Record, Int>)
    case flag(WritableKeyPath<Record, Bool>)
    case date(WritableKeyPath<Record, Date>)
    case attachment(WritableKeyPath<Record, String>)
    case attachments(WritableKeyPath<Record, [String]>)
  }

  /// The column's header, and the label of its field in the inspector.
  public let title: String
  let field: Field
  /// Its place among the browser's columns, which two columns with one title still tell apart.
  var index = 0

  public var id: Int { index }

  /// A text field.
  public init(_ title: String, _ key: WritableKeyPath<Record, String>) { self.init(title, field: .text(key)) }

  /// A number field.
  public init(_ title: String, _ key: WritableKeyPath<Record, Double>) { self.init(title, field: .number(key)) }

  /// A whole number field.
  public init(_ title: String, _ key: WritableKeyPath<Record, Int>) { self.init(title, field: .integer(key)) }

  /// A field shown as a switch.
  public init(_ title: String, _ key: WritableKeyPath<Record, Bool>) { self.init(title, field: .flag(key)) }

  /// A date field, edited without the time of day.
  public init(_ title: String, _ key: WritableKeyPath<Record, Date>) { self.init(title, field: .date(key)) }

  /// A field holding one attachment's path.
  public init(_ title: String, attachment key: WritableKeyPath<Record, String>) { self.init(title, field: .attachment(key)) }

  /// A field holding a list of attachment paths.
  public init(_ title: String, attachments key: WritableKeyPath<Record, [String]>) { self.init(title, field: .attachments(key)) }

  init(_ title: String, field: Field) {
    self.title = title
    self.field = field
  }
}

extension Column.Field {
  /// The text search matches: a text field's value, or the names of the attachments a field holds.
  func searchText(of record: Record) -> [String] {
    switch self {
    case .text(let key): [record[keyPath: key]]
    case .attachment(let key): [Self.name(of: record[keyPath: key])]
    case .attachments(let key): record[keyPath: key].map(Self.name)
    case .number, .integer, .flag, .date: []
    }
  }

  private static func name(of path: String) -> String { URL(filePath: path).lastPathComponent }

  func compare(_ first: Record, _ second: Record) -> ComparisonResult {
    switch self {
    case .text(let key): first[keyPath: key].localizedStandardCompare(second[keyPath: key])
    case .number(let key): Self.order(first[keyPath: key], second[keyPath: key])
    case .integer(let key): Self.order(first[keyPath: key], second[keyPath: key])
    case .flag(let key): Self.order(first[keyPath: key] ? 1 : 0, second[keyPath: key] ? 1 : 0)
    case .date(let key): Self.order(first[keyPath: key], second[keyPath: key])
    case .attachment(let key): first[keyPath: key].localizedStandardCompare(second[keyPath: key])
    case .attachments(let key): Self.order(first[keyPath: key].count, second[keyPath: key].count)
    }
  }

  private static func order<Value: Comparable>(_ first: Value, _ second: Value) -> ComparisonResult {
    if first < second { return .orderedAscending }

    return first > second ? .orderedDescending : .orderedSame
  }

  /// The attachment paths the field holds.
  func paths(in record: Record) -> [String] {
    switch self {
    case .attachment(let key): record[keyPath: key].isEmpty ? [] : [record[keyPath: key]]
    case .attachments(let key): record[keyPath: key]
    case .text, .number, .integer, .flag, .date: []
    }
  }
}

/// The order a clicked column header sets.
@_spi(Host)
public struct RecordOrder<Record: AppletRecord>: SortComparator {
  let field: Column<Record>.Field
  public var order: SortOrder

  /// Orders records by `column`'s field in `order`.
  public init(_ column: Column<Record>, order: SortOrder = .forward) {
    field = column.field
    self.order = order
  }

  public func compare(_ first: Record, _ second: Record) -> ComparisonResult {
    let result = field.compare(first, second)
    guard order == .reverse else { return result }

    switch result {
    case .orderedAscending: return .orderedDescending
    case .orderedDescending: return .orderedAscending
    case .orderedSame: return .orderedSame
    }
  }
}

/// Builds a `RecordBrowser`'s columns from the `Column` values listed in its closure, with `if` and `switch` allowed.
@resultBuilder
public enum ColumnBuilder<Record: AppletRecord> {
  public static func buildExpression(_ column: Column<Record>) -> [Column<Record>] { [column] }

  public static func buildBlock(_ parts: [Column<Record>]...) -> [Column<Record>] { parts.flatMap(\.self) }

  public static func buildOptional(_ parts: [Column<Record>]?) -> [Column<Record>] { parts ?? [] }

  public static func buildEither(first parts: [Column<Record>]) -> [Column<Record>] { parts }

  public static func buildEither(second parts: [Column<Record>]) -> [Column<Record>] { parts }
}
