/// Values by key within a budget of bytes. Past the budget the older half goes, so the values used last stay.
struct ByteBudgetCache<Key: Hashable, Value> {
  let budget: Int
  private var values: [Key: (value: Value, bytes: Int)] = [:]
  /// The keys, oldest first.
  private var order: [Key] = []
  private var bytes = 0

  init(budget: Int) {
    self.budget = budget
  }

  subscript(key: Key) -> Value? { values[key]?.value }

  /// Keeps `value` for `key`, counted as `size` bytes.
  mutating func insert(_ value: Value, for key: Key, bytes size: Int) {
    if let old = values.updateValue((value, size), forKey: key) {
      bytes -= old.bytes
    } else {
      order.append(key)
    }

    bytes += size
  }

  mutating func remove(_ key: Key) {
    guard let old = values.removeValue(forKey: key) else { return }

    bytes -= old.bytes

    if let index = order.lastIndex(of: key) { order.remove(at: index) }
  }

  /// Drops the older half once the values pass the budget.
  mutating func trim() {
    guard bytes > budget else { return }

    for key in order.prefix(order.count / 2) { bytes -= values.removeValue(forKey: key)?.bytes ?? 0 }

    order.removeFirst(order.count / 2)
  }
}
