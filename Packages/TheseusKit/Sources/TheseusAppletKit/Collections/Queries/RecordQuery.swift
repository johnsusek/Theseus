import Foundation

/// Which records of a collection to read, and in what order. Its clauses compare the JSON in the record files, so they can name a key
/// the record type does not have.
///
/// ```swift
/// @AppletCollection("items", query: .where("done", .eq, false).order(by: "name").limit(50))
/// private var open: [Item]
/// ```
///
/// A record matches when it passes every `where` clause. A key its file lacks passes none of them, not even `ne`, and neither does a
/// value of another type than the clause's: numbers compare with numbers, strings with strings and booleans with booleans. A query the
/// kit cannot run, such as one with more than 10 clauses, reads as empty and says why in the console.
public struct RecordQuery: Sendable {
  /// How a clause compares a record's value with its own.
  public enum Operator: Sendable {
    case eq
    /// Holds a value of the same type that is not equal. Compared with null, any value that is not null.
    case ne
    case lt
    case lte
    case gt
    case gte
    /// Holds one of the values in the clause's array.
    case `in`
    /// Holds a value of a type in the clause's array that is none of its values.
    case notIn
    /// Holds an array with the clause's value in it.
    case arrayContains
  }

  struct Clause: Sendable {
    let field: String
    let comparison: Operator
    /// Nil when the value does not encode to JSON.
    let value: RecordValue?
  }

  struct Order: Sendable {
    let field: String
    let descending: Bool
  }

  static let maxClauses = 10
  static let maxLimit = 1000

  private(set) var clauses: [Clause] = []
  private(set) var order: Order?
  private(set) var limit = 100

  /// The first 100 records by id.
  public init() {}

  /// The records whose `field` compares with `value`, which is encoded as a record's own values are.
  public static func `where`<Value: Encodable>(_ field: String, _ comparison: Operator, _ value: Value) -> Self { Self().where(field, comparison, value) }

  /// The records that have `field`, sorted by it.
  public static func order(by field: String, descending: Bool = false) -> Self { Self().order(by: field, descending: descending) }

  /// At most `count` records, from 1 to 1000.
  public static func limit(_ count: Int) -> Self { Self().limit(count) }

  /// Keeps the records whose `field` also compares with `value`. A query takes 10 clauses.
  public func `where`<Value: Encodable>(_ field: String, _ comparison: Operator, _ value: Value) -> Self {
    var query = self
    query.clauses.append(Clause(field: field, comparison: comparison, value: RecordValue(encoding: value)))
    return query
  }

  /// Sorts by `field`, leaving out records that lack it, and those with the same value by id. Strings sort by their characters'
  /// Unicode values, so "Z" comes before "a". A sorted query is one page and has no next one.
  public func order(by field: String, descending: Bool = false) -> Self {
    var query = self
    query.order = Order(field: field, descending: descending)
    return query
  }

  /// Reads at most `count` records, from 1 to 1000; 100 when not set.
  public func limit(_ count: Int) -> Self {
    var query = self
    query.limit = count
    return query
  }

  /// Why the query cannot run, nil when it can.
  var problem: String? {
    if clauses.count > Self.maxClauses { return "a query takes at most \(Self.maxClauses) where clauses" }
    if !(1...Self.maxLimit).contains(limit) { return "a query's limit is from 1 to \(Self.maxLimit)" }

    for clause in clauses {
      guard let value = clause.value else { return "the value compared with \"\(clause.field)\" does not encode to JSON" }

      if [.in, .notIn].contains(clause.comparison), value.array == nil { return "in and notIn compare \"\(clause.field)\" with an array" }
    }

    return nil
  }

  func matches(_ fields: [String: RecordValue]) -> Bool {
    clauses.allSatisfy { clause in
      guard let held = fields[clause.field], let value = clause.value else { return false }

      return clause.comparison.holds(held, value)
    }
  }
}

extension RecordQuery.Operator {
  func holds(_ held: RecordValue, _ value: RecordValue) -> Bool {
    switch self {
    case .eq: held == value
    case .ne: value == .null ? held != .null : held.isSameType(as: value) && held != value
    case .lt: held.isOrdered(with: value) && held < value
    case .lte: held.isOrdered(with: value) && held <= value
    case .gt: held.isOrdered(with: value) && held > value
    case .gte: held.isOrdered(with: value) && held >= value
    case .in: value.array?.contains(held) ?? false
    case .notIn: value.array.map { $0.isEmpty || ($0.contains(where: held.isSameType) && !$0.contains(held)) } ?? false
    case .arrayContains: held.array?.contains(value) ?? false
    }
  }
}
