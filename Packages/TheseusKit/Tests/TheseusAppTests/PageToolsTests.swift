import ClaudeEngine
import Foundation
import Testing
@testable import TheseusApp
import TheseusCore

@MainActor
struct PageToolsTests {
  @Test func aBadCoordinateNamesThePagesUnits() throws {
    #expect(try PageTools.point([3, 4], in: "page px") == CGPoint(x: 3, y: 4))

    do {
      _ = try PageTools.point(["x"], "start_coordinate", in: "the tab's points")
      Issue.record("A coordinate without two numbers was taken.")
    } catch {
      #expect(error.localizedDescription == "start_coordinate must be [x, y] in the tab's points.")
    }
  }
}
