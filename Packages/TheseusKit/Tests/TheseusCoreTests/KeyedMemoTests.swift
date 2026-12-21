import Testing
@testable import TheseusCore

struct KeyedMemoTests {
  @Test func aValueIsKeptWhileItsKeyHolds() {
    let memo = KeyedMemo<String, Int, String>()
    var made = 0
    let make = { (text: String) in { () -> String in made += 1; return text } }

    #expect(memo.value("a", key: 1, make: make("first")) == "first")
    #expect(memo.value("a", key: 1, make: make("second")) == "first")
    #expect(memo.value("b", key: 1, make: make("other")) == "other")
    #expect(memo.value("a", key: 2, make: make("third")) == "third")
    #expect(memo.value("a", key: 2, make: make("fourth")) == "third")
    #expect(made == 3)
  }

  @Test func aValueNoLongerCurrentIsMadeAgain() {
    let memo = KeyedMemo<Int, String, Int>()

    #expect(memo.value(7, key: "k", make: { 1 }) == 1)
    #expect(memo.value(7, key: "k", isCurrent: { $0 > 1 }, make: { 2 }) == 2)
    #expect(memo.value(7, key: "k", isCurrent: { $0 > 1 }, make: { 3 }) == 2)
  }

  @Test func removingAllForgetsEveryValue() {
    let memo = KeyedMemo<Int, Int, String>()
    _ = memo.value(1, key: 0) { "one" }
    _ = memo.value(2, key: 0) { "two" }
    memo.removeAll()

    #expect(memo.value(1, key: 0) { "new one" } == "new one")
    #expect(memo.value(2, key: 0) { "new two" } == "new two")
  }
}
