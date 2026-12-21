import Testing
@testable import TheseusRenderer

struct ByteBudgetCacheTests {
  @Test func pastTheBudgetTheOlderHalfGoes() {
    var cache = ByteBudgetCache<String, Int>(budget: 10)

    for (index, key) in ["a", "b", "c", "d"].enumerated() { cache.insert(index, for: key, bytes: 4) }

    cache.trim()

    #expect(cache["a"] == nil && cache["b"] == nil)
    #expect(cache["c"] == 2 && cache["d"] == 3)

    // Eight bytes are left, under the budget, so nothing more goes.
    cache.trim()

    #expect(cache["c"] == 2)
  }

  @Test func aRemovedValueNoLongerCounts() {
    var cache = ByteBudgetCache<String, Int>(budget: 10)
    cache.insert(1, for: "big", bytes: 9)
    cache.insert(2, for: "small", bytes: 2)
    cache.remove("big")
    cache.trim()

    #expect(cache["big"] == nil)
    #expect(cache["small"] == 2)
  }
}
