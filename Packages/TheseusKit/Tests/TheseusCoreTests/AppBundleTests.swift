import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppBundleTests {
  private let stub = URL(filePath: "/usr/bin/true")

  private func iconFile(_ contents: String = "icon") throws -> URL {
    let file = FileManager.default.temporaryDirectory.appending(path: "app-bundle-icon-\(UUID().uuidString).icns")
    try Data(contents.utf8).write(to: file)
    return file
  }

  private func source(id: String = "probe", name: String = "Probe", theseus: String = "/Applications/Theseus.app", icon: URL? = nil) throws -> AppBundle.Source {
    AppBundle.Source(id: id, name: name, theseus: URL(filePath: theseus, directoryHint: .isDirectory), stub: stub, icon: try icon ?? iconFile(), minimumSystemVersion: "26.0", missingMessage: "Theseus is missing.")
  }

  private func plist(_ data: Data) throws -> [String: Any] {
    try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "app-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func infoNamesTheAppAndTheseus() throws {
    let info = try plist(AppBundle.info(source()))

    #expect(info["CFBundleName"] as? String == "Probe")
    #expect(info["CFBundleDisplayName"] as? String == "Probe")
    #expect(info["CFBundleIdentifier"] as? String == "net.johnsolo.Theseus.app.probe")
    #expect(info["CFBundleExecutable"] as? String == "AppStub")
    #expect(info["CFBundleIconFile"] as? String == "AppIcon")
    #expect(info["CFBundlePackageType"] as? String == "APPL")
    #expect(info["NSPrincipalClass"] as? String == "NSApplication")
    #expect(info["NSHighResolutionCapable"] as? Bool == true)
    #expect(info["LSMinimumSystemVersion"] as? String == "26.0")
    #expect(info["TheseusApp"] as? String == "probe")
    #expect(info["TheseusPath"] as? String == "/Applications/Theseus.app")
    #expect(info["TheseusMissing"] as? String == "Theseus is missing.")
  }

  @Test func entitlementsGrantOnlyTheRendezvousAndTwoReads() throws {
    let entitlements = try plist(AppBundle.entitlements(source(theseus: "/Users/beta/Applications/Theseus.app")))

    #expect(Set(entitlements.keys) == [
      "com.apple.security.app-sandbox",
      "com.apple.security.temporary-exception.mach-lookup.global-name",
      "com.apple.security.temporary-exception.files.absolute-path.read-only",
      "com.apple.security.temporary-exception.sbpl"
    ])
    #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
    #expect(entitlements["com.apple.security.temporary-exception.mach-lookup.global-name"] as? [String] == ["net.johnsolo.Theseus.apps"])

    let reads = try #require(entitlements["com.apple.security.temporary-exception.files.absolute-path.read-only"] as? [String])
    #expect(reads.count == 2)
    #expect(reads[0] == "/Users/beta/Applications/Theseus.app/")
    #expect(reads[1].hasSuffix("/Library/Caches/net.johnsolo.Theseus/Apps/probe/"))
    #expect(reads[1].hasPrefix("/"))
    #expect(entitlements["com.apple.security.temporary-exception.sbpl"] as? [String] == AppBundle.sandboxRules)
  }

  @Test func theSandboxDeniesLaunchesTheKeychainAndDistributedNotifications() {
    let rules = AppBundle.sandboxRules.joined(separator: "\n")

    for denied in ["(deny lsopen)", "(deny process-fork)", "(deny process-exec* (subpath \"/\"))", "com.apple.SecurityServer", "/Library/Keychains", "com.apple.distributed_notifications@Uv3", "com.apple.trustd.agent"] {
      #expect(rules.contains(denied), "\(denied)")
    }

    #expect(!rules.contains("com.apple.tccd"))
  }

  @Test func plistsAreTheSameBytesEachTime() throws {
    #expect(try AppBundle.info(source()) == AppBundle.info(source()))
    #expect(try AppBundle.entitlements(source()) == AppBundle.entitlements(source()))
  }

  private func record(for source: AppBundle.Source) throws -> AppBundle.Record {
    AppBundle.Record(
      bundle: "/Users/beta/Applications/Theseus Apps/Probe.app", bundleIdentifier: "net.johnsolo.Theseus.app.probe", codeHash: "ab12",
      theseus: source.theseus.path, stub: try AppBundle.codeHash(of: stub), entitlements: AppBundle.hash(try AppBundle.entitlements(source)), info: AppBundle.hash(try AppBundle.info(source)),
      icon: AppBundle.hash(try Data(contentsOf: source.icon))
    )
  }

  @Test func anotherIconRewritesTheBundle() throws {
    let current = try record(for: source())

    #expect(try AppBundle.isStale(current, for: source(icon: iconFile("other"))))
  }

  @Test func aBundleRewrittenWithANewIconRecordsANewCodeHash() async throws {
    let library = try temporaryFolder()
    let folder = try AppBundle.createEntry(named: "Probe", in: library)
    let id = "icon-test-\(UUID().uuidString.prefix(8).lowercased())"
    let bundle = library.appending(path: "Icon.app", directoryHint: .isDirectory)
    let first = try await AppBundle.write(source(id: id, icon: iconFile("one")), at: bundle, folder: folder)
    let again = try await AppBundle.write(source(id: id, icon: iconFile("one")), at: bundle, folder: folder)
    let second = try await AppBundle.write(source(id: id, icon: iconFile("two")), at: bundle, folder: folder)

    #expect(first.codeHash != second.codeHash)
    #expect(first.icon != second.icon)
    #expect(first.icon == again.icon)
    #expect(try AppBundle.record(of: folder) == second)
    #expect(try AppBundle.codeHash(of: bundle) == second.codeHash)
    #expect(try Data(contentsOf: bundle.appending(path: "Contents/Resources/AppIcon.icns")) == Data("two".utf8))
    #expect(try !AppBundle.isStale(second, for: source(id: id, icon: iconFile("two"))))
    #expect(try AppBundle.isStale(second, for: source(id: id, icon: iconFile("one"))))

    try FileManager.default.removeItem(at: AppBundle.buildFolder(for: id))
  }

  @Test func aBundleWrittenFromTheSameSourceIsCurrent() throws {
    let stale = try AppBundle.isStale(record(for: source()), for: source())

    #expect(!stale)
  }

  @Test func anotherTheseusPathRewritesTheBundle() throws {
    #expect(try AppBundle.isStale(record(for: source()), for: source(theseus: "/Users/beta/Applications/Theseus.app")))
  }

  @Test func anotherStubRewritesTheBundle() throws {
    var changed = try record(for: source())
    changed.stub = "00"

    #expect(try AppBundle.isStale(changed, for: source()))
  }

  @Test func changedEntitlementsOrInfoRewriteTheBundle() throws {
    var entitlements = try record(for: source())
    entitlements.entitlements = "00"

    #expect(try AppBundle.isStale(entitlements, for: source()))
    #expect(try AppBundle.isStale(record(for: source()), for: source(name: "Garage")))
  }

  @Test func recordRoundTripsThroughBundleJSON() throws {
    let library = try temporaryFolder()
    let folder = try AppBundle.createEntry(named: "Probe", in: library)
    let written = try record(for: source())
    let encoder = JSONEncoder()

    #expect(try AppBundle.record(of: folder) == nil)

    try encoder.encode(written).write(to: AppBundle.recordFile(in: AppBundle.entry(of: folder)))

    #expect(try AppBundle.record(of: folder) == written)
  }

  @Test func codeHashIsHex() throws {
    let hash = try AppBundle.codeHash(of: stub)

    #expect(hash.count == 40)
    #expect(hash.allSatisfy { $0.isHexDigit })
  }

  @Test func slugsFoldNamesAndNumberClashes() {
    #expect(AppBundle.slug("Home Inventory") { _ in false } == "home-inventory")
    #expect(AppBundle.slug("  Café   Menü! ") { _ in false } == "cafe-menu")
    #expect(AppBundle.slug("日本") { _ in false } == "app")
    #expect(AppBundle.slug("Probe") { ["probe", "probe-2"].contains($0) } == "probe-3")
    #expect(AppBundle.slug(String(repeating: "a", count: 60)) { _ in false }.count == 40)
  }

  @Test func newEntryHoldsOnlyTheName() throws {
    let library = try temporaryFolder()
    let first = try AppBundle.createEntry(named: "Probe", in: library)
    let second = try AppBundle.createEntry(named: "Probe", in: library)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: LocalArtifact.manifestFile(in: first))) as? [String: String]

    #expect(first.path.hasSuffix("/probe/app"))
    #expect(second.path.hasSuffix("/probe-2/app"))
    #expect(manifest == ["name": "Probe"])
  }

  @Test func bundleNamesSkipAnotherAppsBundle() throws {
    let folder = try temporaryFolder()
    let taken = folder.appending(path: "Probe.app/Contents", directoryHint: .isDirectory)

    #expect(AppBundle.bundleURL(name: "Probe", id: "probe", in: folder).lastPathComponent == "Probe.app")

    try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
    try AppBundle.info(source()).write(to: taken.appending(path: "Info.plist"))

    #expect(AppBundle.bundleURL(name: "Probe", id: "probe", in: folder).lastPathComponent == "Probe.app")
    #expect(AppBundle.bundleURL(name: "Probe", id: "probe-2", in: folder).lastPathComponent == "Probe 2.app")
    #expect(AppBundle.bundleURL(name: "a/b:c", id: "x", in: folder).lastPathComponent == "a-b-c.app")
  }
}
