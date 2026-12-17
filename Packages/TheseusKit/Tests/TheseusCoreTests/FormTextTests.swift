import ClaudeEngine
import Foundation
import Testing
@testable import TheseusCore

struct FormTextTests {
  @Test func numbersOfEverySizeAndSign() throws {
    let values = try JSONDecoder().decode([JSONValue].self, from: Data("[42, -42, 1e20, -1e20, 2.5, -0.25, \"x\", true]".utf8))

    #expect(values.map(\.formText) == ["42", "-42", "100000000000000000000", "-100000000000000000000", "2.5", "-0.25", "x", "true"])
  }
}
