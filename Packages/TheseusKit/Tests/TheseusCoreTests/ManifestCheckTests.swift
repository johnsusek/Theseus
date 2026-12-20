import Foundation
import Testing
@testable import TheseusCore

@Suite struct ManifestCheckTests {
  private let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)

  /// A library holding one app at `pantry/app` with `manifest`, removed by the caller.
  private func libraryApp(manifest: String) throws -> (library: URL, entry: URL, app: URL) {
    let library = FileManager.default.temporaryDirectory.appending(path: "ManifestCheckTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let entry = library.appending(path: "pantry", directoryHint: .isDirectory)
    let app = entry.appending(path: "app", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    try Data(manifest.utf8).write(to: LocalArtifact.manifestFile(in: app))
    return (library, entry, app)
  }

  private func linkSource() -> AppSource { AppSource(address: "theseus://github.com/someone/apps/pantry", ref: nil, commit: String(repeating: "ab", count: 20)) }

  @Test func aManifestThatReadsCarriesItsHashAndGrants() throws {
    let data = Data(#"{"name": "Pantry", "capabilities": {"open": {}}}"#.utf8)
    let check = try ManifestCheck(data: data, folder: folder)

    #expect(check.hash == LocalArtifact.hash(data))
    #expect(check.manifest.name == "Pantry")
    #expect(check.grants.capabilities == [.open])
    #expect(try check.source() == nil)
    #expect(try check.refusal() == nil)
  }

  @Test func anUnknownCapabilityIsRefused() throws {
    let check = try ManifestCheck(data: Data(#"{"name": "Pantry", "capabilities": {"teleport": {}}}"#.utf8), folder: folder)

    #expect(try check.refusal() == .unknown(["teleport"]))
  }

  @Test func aManifestThatDoesNotDecodeThrows() {
    #expect(throws: (any Error).self) { try ManifestCheck(data: Data("{".utf8), folder: folder) }
    #expect(throws: (any Error).self) { try ManifestCheck(data: Data(#"{"name": "Line\nBreak"}"#.utf8), folder: folder) }
  }

  @Test func aLinkedAppAskingForConversationsIsRefused() throws {
    let (library, entry, app) = try libraryApp(manifest: #"{"name": "Pantry", "capabilities": {"conversations": {}, "teleport": {}}}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    #expect(try ManifestCheck(folder: app, library: library).refusal() == .unknown(["teleport"]))

    try linkSource().write(in: entry)
    let check = try ManifestCheck(folder: app, library: library)

    #expect(try check.source() != nil)
    #expect(try check.refusal() == .linkedConversations)
  }

  @Test func aSymlinkedSpellingFindsTheSameSource() throws {
    let (library, entry, app) = try libraryApp(manifest: #"{"name": "Pantry", "capabilities": {"conversations": {}}}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try linkSource().write(in: entry)
    let alias = library.appending(path: "alias", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: entry)
    let check = try ManifestCheck(folder: alias.appending(path: "app", directoryHint: .isDirectory), library: library)

    #expect(try check.source() == linkSource())
    #expect(try check.refusal() == .linkedConversations)
  }

  /// source.json is read only where it can change the outcome: never for a granted app, and for one that is not granted only when
  /// its manifest asks for conversations.
  @Test func aBrokenSourceRefusesOnlyWhereItCanChangeTheOutcome() throws {
    let (library, entry, app) = try libraryApp(manifest: #"{"name": "Pantry", "capabilities": {"conversations": {}}}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try Data("{".utf8).write(to: AppSource.file(in: entry))
    let asking = try ManifestCheck(folder: app, library: library)
    let plain = try ManifestCheck(data: Data(#"{"name": "Pantry"}"#.utf8), folder: app, library: library)
    let key = ExtensionRegistry.key(for: app)
    let granted = ExtensionRegistry(artifacts: [key: .init(granted: ["conversations": .init()])])
    let approvedAsking = ExtensionRegistry(artifacts: [key: .init(manifestHash: asking.hash)])
    let approvedPlain = ExtensionRegistry(artifacts: [key: .init(manifestHash: plain.hash)])

    #expect(throws: (any Error).self) { try asking.refusal() }
    #expect(try plain.refusal() == nil)
    #expect(granted.approval(of: app, check: asking) == .on)
    #expect(approvedAsking.approval(of: app, check: asking) == .unapproved)
    #expect(approvedPlain.approval(of: app, check: plain) == .on)
  }
}
