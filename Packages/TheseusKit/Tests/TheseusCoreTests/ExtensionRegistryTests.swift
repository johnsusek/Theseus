import Foundation
import Testing
@testable import TheseusCore

@Suite struct ExtensionRegistryTests {
  private func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "ExtensionRegistryTests-\(UUID().uuidString)", directoryHint: .isDirectory) }

  @Test func approvalFollowsTheEntry() {
    let folder = URL(filePath: "/tmp/project/.claude/extensions/tip-calc", directoryHint: .isDirectory)
    var registry = ExtensionRegistry()

    #expect(registry.approval(of: folder) == .needsApproval)

    registry.extensions[folder.path] = ExtensionRegistry.Entry(approvedAt: .now)
    #expect(registry.approval(of: folder) == .on)

    registry.extensions[folder.path]?.enabled = false
    #expect(registry.approval(of: folder) == .off)

    registry.extensions[folder.path]?.crashed = true
    #expect(registry.approval(of: folder) == .crashed)
  }

  @Test func theStoreKeepsTheRegistryMarkerAndImages() throws {
    let store = ExtensionStore(folder: temporaryFolder())
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: store.folder) } }

    #expect(try store.readRegistry() == ExtensionRegistry())
    #expect(try store.readMarker().isEmpty)
    #expect(try store.readImages() == nil)

    let registry = ExtensionRegistry(extensions: ["/a/b": ExtensionRegistry.Entry(approvedAt: Date(timeIntervalSince1970: 1_800_000_000), name: "Tip Calc")])
    let images = ExtensionImages(launchedAt: Date(timeIntervalSince1970: 1_800_000_000), folders: ["2B3C0D6A-3E7F-3C62-9A5B-0D1E2F3A4B5C": "/a/b"])

    try store.writeRegistry(registry)
    try store.writeMarker(["/a/b", "/a/c"])
    try store.writeImages(images)

    #expect(try store.readRegistry() == registry)
    #expect(try store.readMarker() == ["/a/b", "/a/c"])
    #expect(try store.readImages() == images)

    try store.writeMarker([])
    #expect(!FileManager.default.fileExists(atPath: store.markerFile.path))
    try store.writeMarker([])
  }

  /// A report cut down to the fields read: the header line, then a body whose crashed thread has frames in the app and an extension.
  private let report = """
    {"app_name":"Theseus","bug_type":"309","name":"Theseus"}
    {
      "faultingThread": 1,
      "threads": [
        {"frames": [{"imageIndex": 0}]},
        {"triggered": true, "frames": [{"imageIndex": 1, "symbol": "Main.body"}, {"imageIndex": 0}, {"imageIndex": 9}]}
      ],
      "usedImages": [
        {"uuid": "11111111-2222-3333-4444-555555555555", "name": "Theseus"},
        {"uuid": "2b3c0d6a-3e7f-3c62-9a5b-0d1e2f3a4b5c", "name": "4.dylib"},
        {"uuid": "99999999-2222-3333-4444-555555555555", "name": "Other"}
      ]
    }
    """

  @Test func aReportNamesTheImagesOnTheCrashedThread() {
    #expect(CrashReport.crashedImages(in: report) == [UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, UUID(uuidString: "2B3C0D6A-3E7F-3C62-9A5B-0D1E2F3A4B5C")!])
    #expect(CrashReport.crashedImages(in: "not a report").isEmpty)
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

  @Test func extensionFoldersAreTheVisibleFolders() throws {
    let parent = temporaryFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    #expect(ExtensionSources.folders(in: parent).isEmpty)

    for name in ["tip-calc", "Serving 10", "serving-2", ".hidden"] { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }

    try Data().write(to: parent.appending(path: "registry.json"))

    #expect(ExtensionSources.folders(in: parent).map(\.lastPathComponent) == ["Serving 10", "serving-2", "tip-calc"])
  }
}
