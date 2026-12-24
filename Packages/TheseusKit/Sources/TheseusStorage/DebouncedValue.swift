import Foundation

/// A file's value held in memory like `StoredValue`, for a value that changes often, such as text saved on every keystroke. The value
/// is written `delay` after the first change not yet written, with every change made by then, off the main actor and after the write
/// before it; `flush()` writes what is waiting, as the app quits. While the file is unreadable, changes hold in memory and nothing is
/// written over it.
@MainActor
public final class DebouncedValue<Value: Codable & Sendable> {
  private var stored: StoredValue<Value>
  private let delay: Duration
  private var scheduledWrite: Task<Void, Never>?
  private var diskWrite: Task<Void, Never>?
  private var revision = 0

  /// The value in memory, with every change made so far.
  public var value: Value { stored.value }
  /// Why the file did not read, nil once it reads; while set, nothing is written.
  public var readError: (any Error)? { stored.readError }
  /// The file's location.
  public var url: URL { stored.file.url }

  /// Reads `file`, or takes `defaultValue` when it is missing, and writes each change `delay` after it.
  public init(_ file: StoreFile<Value>, default defaultValue: Value, delay: Duration) {
    stored = StoredValue(file, default: defaultValue)
    self.delay = delay
  }

  /// Changes the value and schedules its write, unless the file is unreadable.
  public func change(_ change: (inout Value) -> Void) {
    change(&stored.value)
    guard stored.readError == nil else { return }

    revision += 1
    guard scheduledWrite == nil else { return }

    scheduledWrite = Task { [weak self, delay] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return
      }

      guard !Task.isCancelled, let self else { return }

      scheduledWrite = nil
      write()
    }
  }

  /// Reads an unreadable file again, which replaces the changes held in memory with the file and lets writes through once it reads.
  /// A readable file is left alone, since it can have newer changes waiting to be written.
  public func reloadIfUnreadable() {
    if stored.readError != nil { stored.reload() }
  }

  /// Writes the latest value and waits for every write before it.
  public func flush() async {
    while true {
      let revision = revision

      if let scheduledWrite {
        scheduledWrite.cancel()
        self.scheduledWrite = nil
        write()
      }

      await diskWrite?.value
      if revision == self.revision { return }
    }
  }

  private func write() {
    let previous = diskWrite
    diskWrite = Task.detached(priority: .utility) { [file = stored.file, value = stored.value] in
      await previous?.value

      do {
        try file.write(value)
      } catch {
        log.error("Could not save \(file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}
