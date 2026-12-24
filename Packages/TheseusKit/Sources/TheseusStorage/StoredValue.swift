import Foundation

/// A file's value held in memory, read at init and saved whole. A missing file reads as the default. A file that exists but does not
/// read is kept for the user to repair: the value stays as it was, the error stays in `readError`, and every save throws it until a
/// `reload()` reads the file.
public struct StoredValue<Value: Codable> {
  /// The file the value reads from and saves to.
  public let file: StoreFile<Value>
  /// The value in memory; changing it writes nothing until a save.
  public var value: Value
  /// Why the file did not read, nil once it reads.
  public private(set) var readError: (any Error)?
  private let defaultValue: Value

  /// Reads `file`, or takes `defaultValue` when it is missing.
  public init(_ file: StoreFile<Value>, default defaultValue: Value) {
    self.file = file
    self.defaultValue = defaultValue
    value = defaultValue
    reload()
  }

  /// Reads the file again, which clears `readError` once it reads.
  public mutating func reload() {
    do {
      value = try file.read() ?? defaultValue
      readError = nil
    } catch {
      let path = file.url.path
      log.error("\(path, privacy: .public) not read, so it will not be saved over: \(error.localizedDescription, privacy: .public)")
      readError = error
    }
  }

  /// Writes the value as it is in memory.
  public func save() throws {
    if let readError { throw readError }

    try file.write(value)
  }

  /// Writes `proposed` and makes it the value only once the write succeeds, so a failed save leaves both as they were.
  public mutating func save(_ proposed: Value) throws {
    if let readError { throw readError }

    try file.write(proposed)
    value = proposed
  }
}
