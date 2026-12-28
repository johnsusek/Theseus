/// A value a tasks.json task asks for before it runs: a plain `${name}`, or an `${input:id}` with its entry in `inputs`.
public struct TaskVariable: Equatable, Sendable {
  /// One choice of a `pickString` input, written as a string or as `{"label": ..., "value": ...}`.
  public struct Option: Decodable, Hashable, Sendable {
    /// What the picker shows.
    public let label: String
    /// What the command gets.
    public let value: String

    /// Makes a choice.
    public init(label: String, value: String) {
      self.label = label
      self.value = value
    }

    /// Reads either form.
    public init(from decoder: any Decoder) throws {
      do {
        value = try decoder.singleValueContainer().decode(String.self)
        label = value
      } catch {
        let container = try decoder.container(keyedBy: Key.self)
        value = try container.decode(String.self, forKey: .value)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? value
      }
    }

    private enum Key: CodingKey { case label, value }
  }

  /// How the value is entered.
  public enum Kind: Equatable, Sendable {
    case text
    /// Text that is hidden, and neither saved nor logged.
    case password
    case choice([Option])
  }

  /// What stands between the braces, such as `name` or `input:name`.
  public let key: String
  /// The input's description, or the variable's name.
  public let label: String
  /// How the value is entered.
  public let kind: Kind
  /// The value to offer the first time.
  public let defaultValue: String?

  /// Makes a variable.
  public init(key: String, label: String, kind: Kind = .text, defaultValue: String? = nil) {
    self.key = key
    self.label = label
    self.kind = kind
    self.defaultValue = defaultValue
  }

  /// The value to start from: the one used last, else the default. A choice no longer offered falls back to the default, then the first.
  public func initialValue(previous: String?) -> String {
    switch kind {
    case .text: return previous ?? defaultValue ?? ""
    case .password: return defaultValue ?? ""
    case .choice(let options):
      let values = options.map(\.value)
      return [previous, defaultValue].compactMap(\.self).first(where: values.contains) ?? values.first ?? ""
    }
  }
}
