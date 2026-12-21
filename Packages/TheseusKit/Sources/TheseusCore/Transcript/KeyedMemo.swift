/// Something built, which `TranscriptBuilder.discardCache()` forgets.
protocol Forgetting: AnyObject {
  func removeAll()
}

/// A value by id, kept while the key it was made from is unchanged.
final class KeyedMemo<ID: Hashable, Key: Equatable, Value>: Forgetting {
  private var entries: [ID: (key: Key, value: Value)] = [:]

  /// The value kept for `id` when it was made from `key` and `isCurrent` accepts it; otherwise `make`'s, kept in its place.
  func value(_ id: ID, key: Key, isCurrent: (Value) -> Bool = { _ in true }, make: () -> Value) -> Value {
    if let kept = entries[id], kept.key == key, isCurrent(kept.value) { return kept.value }

    let value = make()
    entries[id] = (key, value)
    return value
  }

  func removeAll() { entries = [:] }
}
