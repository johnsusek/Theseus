import Foundation
import Testing
import TheseusCore

struct ShortCountTests {
  let locale = Locale(identifier: "en_US")

  @Test func roundsIntoTheNextUnit() {
    #expect(shortCount(999, locale: locale) == "999")
    #expect(shortCount(54_800, locale: locale) == "54.8k")
    #expect(shortCount(999_940, locale: locale) == "999.9k")
    #expect(shortCount(999_950, locale: locale) == "1M")
    #expect(shortCount(1_250_000, locale: locale) == "1.2M")
  }
}
