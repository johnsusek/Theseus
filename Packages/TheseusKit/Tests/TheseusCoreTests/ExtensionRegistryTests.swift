import Foundation
import Testing
@testable import TheseusCore

@Suite struct ExtensionRegistryTests {
  private func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "ExtensionRegistryTests-\(UUID().uuidString)", directoryHint: .isDirectory) }

  @Test func approvalFollowsTheEntry() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Tip Calc"}"#.utf8)
    var registry = ExtensionRegistry()

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)

    registry.artifacts[folder.path] = ExtensionRegistry.Entry(manifestHash: LocalArtifact.hash(manifest))
    #expect(registry.approval(of: folder, manifest: manifest) == .on)

    registry.artifacts[folder.path]?.enabled = false
    #expect(registry.approval(of: folder, manifest: manifest) == .off)

    registry.artifacts[folder.path]?.crashed = true
    #expect(registry.approval(of: folder, manifest: manifest) == .crashed)
  }

  @Test func aManifestTheseusDidNotRecordIsUnapproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let approved = Data(#"{"name": "Tip Calc"}"#.utf8)
    let changed = Data(#"{"name": "Tip Calc", "capabilities": {"conversations": {}}}"#.utf8)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init(enabled: false, crashed: true, manifestHash: LocalArtifact.hash(approved))])

    #expect(registry.approval(of: folder, manifest: changed) == .unapproved)
    #expect(registry.approval(of: folder, manifest: nil) == .unapproved)
    #expect(ExtensionRegistry(artifacts: [folder.path: .init()]).approval(of: folder, manifest: approved) == .unapproved)
  }

  @Test func anUnknownCapabilityIsNeverApproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Pantry", "capabilities": {"teleport": {}}}"#.utf8)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(manifest), shared: true)])

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)
  }

  @Test func aCapabilityRequiresApprovalByTheUser() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Pantry", "capabilities": {"fetch": {"hosts": ["api.example.com"]}}}"#.utf8)
    var registry = ExtensionRegistry(artifacts: [folder.path: .init(shared: false)])

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)

    registry.recordApproval(of: folder, manifestHash: LocalArtifact.hash(manifest), userConfirmed: true)
    #expect(registry.approval(of: folder, manifest: manifest) == .on)
    #expect(!registry.isShared(folder))

    var external = ExtensionRegistry()
    external.recordApproval(of: folder, manifestHash: LocalArtifact.hash(manifest), userConfirmed: true)
    #expect(external.isShared(folder))
  }

  @Test func sharedOriginFollowsTheSourceRecordInsteadOfTheLibraryFolder() throws {
    let library = temporaryFolder()
    let entry = library.appending(path: "pantry", directoryHint: .isDirectory)
    let folder = entry.appending(path: "app", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    let registry = ExtensionRegistry()
    #expect(!registry.isShared(folder, library: library))

    try AppSource(address: "theseus://github.com/someone/apps/pantry", ref: nil, commit: String(repeating: "ab", count: 20)).write(in: entry)
    #expect(registry.isShared(folder, library: library))
  }

  @Test @MainActor func anOldApprovalCannotGiveALinkedAppConversations() throws {
    let library = temporaryFolder()
    let entry = library.appending(path: "pantry", directoryHint: .isDirectory)
    let folder = entry.appending(path: "app", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    let store = ExtensionStore(folder: library)
    let manifest = Data(#"{"name":"Pantry","capabilities":{"conversations":{}}}"#.utf8)
    try manifest.write(to: LocalArtifact.manifestFile(in: folder))
    try store.writeRegistry(ExtensionRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(manifest), shared: true)]))
    let decisions = ExtensionDecisions(store: store)
    #expect(decisions.approval(of: folder) == .on)

    try AppSource(address: "theseus://github.com/someone/apps/pantry", ref: nil, commit: String(repeating: "ab", count: 20)).write(in: entry)

    #expect(decisions.approval(of: folder) == .unapproved)
    #expect(decisions.approval(of: folder, manifest: manifest) == .unapproved)
  }

  @Test func fetchGrantsItsHosts() throws {
    let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Pantry", "capabilities": {"fetch": {"hosts": ["api.example.com", "*.cdn.example"]}}}"#.utf8)).grants

    #expect(grants.capabilities == [.fetch])
    #expect(grants.hosts == ["api.example.com", "*.cdn.example"])
  }

  @Test func grantsAllowOnlyWhatTheManifestDeclares() throws {
    let declared = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Snippets", "capabilities": {"conversations": {}, "teleport": {}}}"#.utf8)).grants
    let bare = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Tip Calc"}"#.utf8)).grants

    #expect(declared.capabilities == [.conversations])
    #expect(declared.unknown == ["teleport"])
    #expect(declared.allows(.conversations))
    #expect(declared.allows(nil))
    #expect(!bare.allows(.conversations))
    #expect(bare.allows(nil))
    #expect(bare.unknown.isEmpty)
  }

  @Test @MainActor func theDecisionsReadTheManifestOnEveryCall() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "artifact", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let manifest = Data(#"{"name": "Probe"}"#.utf8)
    let store = ExtensionStore(folder: library)

    try manifest.write(to: LocalArtifact.manifestFile(in: folder))
    try store.writeRegistry(ExtensionRegistry(artifacts: [folder.standardizedFileURL.path: .init(manifestHash: LocalArtifact.hash(manifest))]))

    let decisions = ExtensionDecisions(store: store)

    #expect(decisions.approval(of: folder) == .on)

    try Data(#"{"name": "Probe", "capabilities": {"conversations": {}}}"#.utf8).write(to: LocalArtifact.manifestFile(in: folder))
    #expect(decisions.approval(of: folder) == .unapproved)
  }

  @Test func theStoreKeepsTheRegistry() throws {
    let store = ExtensionStore(folder: temporaryFolder())
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: store.folder) } }

    #expect(try store.readRegistry() == ExtensionRegistry())

    let registry = ExtensionRegistry(artifacts: ["/a/b": ExtensionRegistry.Entry(lists: [.init(id: "Bills", title: "Bills", systemImage: "list.bullet")])])

    try store.writeRegistry(registry)
    #expect(try store.readRegistry() == registry)
  }

  @Test func libraryEntriesAreTheVisibleFolders() throws {
    let parent = temporaryFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    #expect(ExtensionSources.folders(in: parent).isEmpty)

    for name in ["tip-calc", "Serving 10", "serving-2", ".hidden"] { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }

    try Data().write(to: parent.appending(path: "registry.json"))

    #expect(ExtensionSources.folders(in: parent).map(\.lastPathComponent) == ["Serving 10", "serving-2", "tip-calc"])
  }

  @Test func anAppKeepsRunningWithItsOldGrantsWhenItsManifestAsksForMore() throws {
    let folder = URL(filePath: "/tmp/library/inventory/app", directoryHint: .isDirectory)
    let before = Data(#"{"name": "Inventory", "capabilities": {"fetch": {"hosts": ["api.example.com"]}}}"#.utf8)
    let after = Data(#"{"name": "Stuff", "capabilities": {"fetch": {"hosts": ["api.example.com", "images.example.com"]}, "ask": {}}}"#.utf8)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(before), granted: ["fetch": .init(hosts: ["api.example.com"])])])
    let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: after)

    #expect(registry.approval(of: folder, manifest: after) == .on)
    #expect(registry.approval(of: folder, manifest: Data("{".utf8)) == .unapproved)

    let grants = try #require(registry.appGrants(of: folder, manifest: manifest))
    #expect(grants.capabilities == [.fetch])
    #expect(grants.hosts == ["api.example.com"])

    let pending = registry.pendingGrants(of: folder, manifest: manifest)
    #expect(Set(pending.keys) == ["fetch", "ask"])
    #expect(pending["fetch"]?.hosts == ["images.example.com"])
  }

  @Test func aCapabilityAnAppDropsIsNoLongerGranted() throws {
    let folder = URL(filePath: "/tmp/library/inventory/app", directoryHint: .isDirectory)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init(granted: ["ask": .init(), "fetch": .init(hosts: ["api.example.com"])])])
    let manifest = LocalArtifact.Manifest(name: "Inventory", capabilities: ["fetch": .init(hosts: [])])

    #expect(registry.appGrants(of: folder, manifest: manifest)?.capabilities == [.fetch])
    #expect(registry.appGrants(of: folder, manifest: manifest)?.hosts == [])
    #expect(registry.pendingGrants(of: folder, manifest: manifest).isEmpty)
  }

  @Test func anArtifactThatIsNoAppHasNoAppGrants() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init()])
    let manifest = LocalArtifact.Manifest(name: "Pantry", capabilities: ["ask": .init()])

    #expect(registry.appGrants(of: folder, manifest: manifest) == nil)
    #expect(registry.pendingGrants(of: folder, manifest: manifest).isEmpty)
  }
}
