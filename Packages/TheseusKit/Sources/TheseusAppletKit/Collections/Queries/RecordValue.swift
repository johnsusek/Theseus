import Foundation

/// A JSON value as queries compare it.
enum RecordValue: Equatable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([RecordValue])
  case object([String: RecordValue])

  /// A value `JSONSerialization` read. It hands booleans and numbers over as one class, told apart by their Core Foundation types.
  init(_ json: Any) {
    switch json {
    case let number as NSNumber: self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
    case let string as String: self = .string(string)
    case let array as [Any]: self = .array(array.map(RecordValue.init))
    case let object as [String: Any]: self = .object(object.mapValues(RecordValue.init))
    default: self = .null
    }
  }

  /// `value` as a record file holds it, nil for one that does not encode, such as an infinite number.
  init?(encoding value: some Encodable) {
    do {
      // JSONSerialization reads only arrays and objects at the top level.
      guard let wrapped = try JSONSerialization.jsonObject(with: JSONEncoder().encode([value])) as? [Any], let json = wrapped.first else { return nil }

      self.init(json)
    } catch {
      // The query reports a value it cannot compare when it is read.
      return nil
    }
  }

  var array: [RecordValue]? {
    guard case .array(let values) = self else { return nil }

    return values
  }

  /// Where values of this type sort among those of others.
  private var rank: Int {
    switch self {
    case .null: 0
    case .bool: 1
    case .number: 2
    case .string: 3
    case .array: 4
    case .object: 5
    }
  }

  func isSameType(as other: RecordValue) -> Bool { rank == other.rank }

  /// Whether one of the two can be less than the other: both are booleans, numbers or strings.
  func isOrdered(with other: RecordValue) -> Bool { isSameType(as: other) && (1...3).contains(rank) }
}

extension RecordValue: Comparable {
  static func < (left: RecordValue, right: RecordValue) -> Bool {
    switch (left, right) {
    case (.bool(let left), .bool(let right)): !left && right
    case (.number(let left), .number(let right)): left < right
    case (.string(let left), .string(let right)): left < right
    default: left.rank < right.rank
    }
  }
}
