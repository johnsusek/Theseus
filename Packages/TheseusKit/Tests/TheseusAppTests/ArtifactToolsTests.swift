import Testing
@testable import TheseusApp

@MainActor
struct ArtifactToolsTests {
  /// The CLI cuts an MCP server's instructions past 4,096 UTF-16 units.
  @Test func theAppletGuideFitsTheCLIsInstructionsLimit() {
    #expect(ArtifactTools.guide.utf16.count <= 4_096)
  }
}
