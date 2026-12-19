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
    let manifest = Data(#"{"name": "Pantry", "capabilities": {"fetch": {"hosts": ["api.example.com"]}}}"#.utf8)
    let registry = ExtensionRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(manifest))])

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)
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

  /// A report cut down to the fields read: the header line, then a body whose crashed thread has frames in the runner and an extension.
  private let report = """
    {"app_name":"TheseusRunner","bug_type":"309","name":"TheseusRunner"}
    {
      "faultingThread": 1,
      "threads": [
        {"frames": [{"imageIndex": 0}]},
        {"triggered": true, "frames": [{"imageIndex": 1, "symbol": "Main.body"}, {"imageIndex": 0}, {"imageIndex": 9}]}
      ],
      "usedImages": [
        {"uuid": "11111111-2222-3333-4444-555555555555", "name": "TheseusRunner"},
        {"uuid": "2b3c0d6a-3e7f-3c62-9a5b-0d1e2f3a4b5c", "path": "/build/4.dylib"},
        {"uuid": "99999999-2222-3333-4444-555555555555", "path": "/build/3.dylib"}
      ]
    }
    """

  @Test func aReportNamesTheImagesOnTheCrashedThread() {
    #expect(CrashReport.crashedImages(in: report) == [UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, UUID(uuidString: "2B3C0D6A-3E7F-3C62-9A5B-0D1E2F3A4B5C")!])
    #expect(CrashReport.crashedImages(in: "not a report").isEmpty)
  }

  @Test func onlyTheFaultingExtensionIsNamedDuringOverlappingLoads() {
    let images = ["99999999-2222-3333-4444-555555555555": "healthy"]
    let dylibs = ["/build/3.dylib": "healthy", "/build/4.dylib": "faulting"]

    #expect(CrashReport.crashedExtensions(in: report, images: images, dylibs: dylibs) == ["faulting"])
  }

  @Test func theNewestReportSinceADateIsRead() throws {
    let folder = temporaryFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let since = Date.now
    let files = [("Theseus-old.ips", "old", since.addingTimeInterval(-60)), ("Theseus-new.ips", "new", since.addingTimeInterval(20)), ("Theseus-newer.ips", "newer", since.addingTimeInterval(40)), ("Other-newest.ips", "other", since.addingTimeInterval(60))]

    #expect(CrashReport.newest(in: folder, process: "Theseus", since: since) == nil)

    for (name, text, date) in files {
      let url = folder.appending(path: name)
      try Data(text.utf8).write(to: url)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    #expect(CrashReport.newest(in: folder, process: "Theseus", since: since) == "newer")
  }

  @Test func libraryEntriesAreTheVisibleFolders() throws {
    let parent = temporaryFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    #expect(ExtensionSources.folders(in: parent).isEmpty)

    for name in ["tip-calc", "Serving 10", "serving-2", ".hidden"] { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }

    try Data().write(to: parent.appending(path: "registry.json"))

    #expect(ExtensionSources.folders(in: parent).map(\.lastPathComponent) == ["Serving 10", "serving-2", "tip-calc"])
  }
}
