import Testing
@testable import TheseusApp

@MainActor
struct LibraryToolsTests {
  /// The CLI cuts an MCP server's instructions past 4,096 UTF-16 units.
  @Test func theAppletGuideFitsTheCLIsInstructionsLimit() {
    #expect(LibraryTools.guide.utf16.count <= 4_096)
  }
}
