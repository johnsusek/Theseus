import Foundation
import Testing
@testable import TheseusCore

@Suite struct ManifestCheckTests {
  @Test func aManifestThatReadsCarriesItsHashAndGrants() throws {
    let data = Data(#"{"name": "Pantry", "capabilities": {"open": {}}}"#.utf8)
    let check = try ManifestCheck(data: data)

    #expect(check.hash == LocalArtifact.hash(data))
    #expect(check.manifest.name == "Pantry")
    #expect(check.grants.capabilities == [.open])
    #expect(check.grants.unknown.isEmpty)
  }

  @Test func anUnknownCapabilityIsKeptApart() throws {
    let check = try ManifestCheck(data: Data(#"{"name": "Pantry", "capabilities": {"teleport": {}}}"#.utf8))

    #expect(check.grants.unknown == ["teleport"])
  }

  @Test func aManifestThatDoesNotDecodeThrows() {
    #expect(throws: (any Error).self) { try ManifestCheck(data: Data("{".utf8)) }
    #expect(throws: (any Error).self) { try ManifestCheck(data: Data(#"{"name": "Line\nBreak"}"#.utf8)) }
  }
}
