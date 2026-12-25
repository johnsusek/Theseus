import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletBundleTests {
  private let stub = URL(filePath: "/usr/bin/true")

  private func iconFile(_ contents: String = "icon") throws -> URL {
    let file = FileManager.default.temporaryDirectory.appending(path: "applet-bundle-icon-\(UUID().uuidString).icns")
    try Data(contents.utf8).write(to: file)
    return file
  }

  private func source(id: String = "probe", name: String = "Probe", theseus: String = "/Applications/Theseus.app", icon: URL? = nil, internet: Bool = false) throws -> AppletBundle.Source {
    AppletBundle.Source(id: id, name: name, theseus: URL(filePath: theseus, directoryHint: .isDirectory), stub: stub, icon: try icon ?? iconFile(), minimumSystemVersion: "26.0", missingMessage: "Theseus is missing.", internet: internet)
  }

  private func plist(_ data: Data) throws -> [String: Any] {
    try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "applet-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func infoNamesTheAppletAndTheseus() throws {
    let info = try plist(AppletBundle.info(source()))

    #expect(info["CFBundleName"] as? String == "Probe")
    #expect(info["CFBundleDisplayName"] as? String == "Probe")
    #expect(info["CFBundleIdentifier"] as? String == "net.johnsolo.Theseus.applet.probe")
    #expect(info["CFBundleExecutable"] as? String == "AppletStub")
    #expect(info["CFBundleIconFile"] as? String == "AppIcon")
    #expect(info["CFBundlePackageType"] as? String == "APPL")
    #expect(info["NSPrincipalClass"] as? String == "NSApplication")
    #expect(info["NSHighResolutionCapable"] as? Bool == true)
    #expect(info["LSMinimumSystemVersion"] as? String == "26.0")
    #expect(info["TheseusApplet"] as? String == "probe")
    #expect(info["TheseusPath"] as? String == "/Applications/Theseus.app")
    #expect(info["TheseusMissing"] as? String == "Theseus is missing.")
  }

  @Test func entitlementsGrantOnlyTheRendezvousAndTwoReads() throws {
    let entitlements = try plist(AppletBundle.entitlements(source(theseus: "/Users/beta/Applications/Theseus.app")))

    #expect(Set(entitlements.keys) == [
      "com.apple.security.app-sandbox",
      "com.apple.security.temporary-exception.mach-lookup.global-name",
      "com.apple.security.temporary-exception.files.absolute-path.read-only",
      "com.apple.security.temporary-exception.sbpl"
    ])
    #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)
    #expect(entitlements["com.apple.security.temporary-exception.mach-lookup.global-name"] as? [String] == ["net.johnsolo.Theseus.applets"])

    let reads = try #require(entitlements["com.apple.security.temporary-exception.files.absolute-path.read-only"] as? [String])
    #expect(reads.count == 2)
    #expect(reads[0] == "/Users/beta/Applications/Theseus.app/")
    #expect(reads[1].hasSuffix("/Library/Caches/net.johnsolo.Theseus/DockApplets/probe/"))
    #expect(reads[1].hasPrefix("/"))
    #expect(entitlements["com.apple.security.temporary-exception.sbpl"] as? [String] == AppletBundle.sandboxRules + AppletBundle.offlineRules)
  }

  @Test func anInternetGrantAddsTheClientEntitlementAndDropsTheNetworkDenials() throws {
    let entitlements = try plist(AppletBundle.entitlements(source(internet: true)))

    #expect(entitlements["com.apple.security.network.client"] as? Bool == true)
    #expect(entitlements["com.apple.security.temporary-exception.sbpl"] as? [String] == AppletBundle.sandboxRules)
    #expect(try AppletBundle.entitlements(source(internet: true)) != AppletBundle.entitlements(source()))
  }

  @Test func theSandboxDeniesLaunchesTheKeychainAndDistributedNotifications() {
    let rules = (AppletBundle.sandboxRules + AppletBundle.offlineRules).joined(separator: "\n")

    for denied in ["(deny lsopen)", "(deny process-fork)", "(deny process-exec* (subpath \"/\"))", "com.apple.SecurityServer", "/Library/Keychains", "com.apple.distributed_notifications@Uv3", "com.apple.trustd.agent", "com.apple.ocspd"] {
      #expect(rules.contains(denied), "\(denied)")
    }

    #expect(!rules.contains("com.apple.tccd"))
  }

  @Test func theOfflineRunnerSlotsHaveTheDockBundlesNetworkRules() throws {
    let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let project = try String(contentsOf: repository.appending(path: "project.yml"), encoding: .utf8)

    #expect(project.contains("network: &offline '(begin \(AppletBundle.offlineRules.joined(separator: " ")))'"))
  }

  @Test func plistsAreTheSameBytesEachTime() throws {
    #expect(try AppletBundle.info(source()) == AppletBundle.info(source()))
    #expect(try AppletBundle.entitlements(source()) == AppletBundle.entitlements(source()))
  }

  private func record(for source: AppletBundle.Source) throws -> AppletBundle.Record {
    AppletBundle.Record(
      bundle: "/Users/beta/Applications/Theseus Applets/Probe.app", bundleIdentifier: "net.johnsolo.Theseus.applet.probe", codeHash: "ab12",
      theseus: source.theseus.path, stub: try AppletBundle.codeHash(of: stub), entitlements: AppletBundle.hash(try AppletBundle.entitlements(source)), info: AppletBundle.hash(try AppletBundle.info(source)),
      icon: AppletBundle.hash(try Data(contentsOf: source.icon))
    )
  }

  @Test func anotherIconRewritesTheBundle() throws {
    let current = try record(for: source())

    #expect(try AppletBundle.isStale(current, for: source(icon: iconFile("other"))))
  }

  @Test func aBundleRewrittenWithANewIconRecordsANewCodeHash() async throws {
    let library = try temporaryFolder()
    let folder = try AppletBundle.createEntry(named: "Probe", in: library)
    let id = "icon-test-\(UUID().uuidString.prefix(8).lowercased())"
    let bundle = library.appending(path: "Icon.app", directoryHint: .isDirectory)
    let first = try await AppletBundle.write(source(id: id, icon: iconFile("one")), at: bundle, folder: folder)
    let again = try await AppletBundle.write(source(id: id, icon: iconFile("one")), at: bundle, folder: folder)
    let second = try await AppletBundle.write(source(id: id, icon: iconFile("two")), at: bundle, folder: folder)

    #expect(first.codeHash != second.codeHash)
    #expect(first.icon != second.icon)
    #expect(first.icon == again.icon)
    #expect(try AppletBundle.record(of: folder) == second)
    #expect(try AppletBundle.codeHash(of: bundle) == second.codeHash)
    #expect(try Data(contentsOf: bundle.appending(path: "Contents/Resources/AppIcon.icns")) == Data("two".utf8))
    #expect(try !AppletBundle.isStale(second, for: source(id: id, icon: iconFile("two"))))
    #expect(try AppletBundle.isStale(second, for: source(id: id, icon: iconFile("one"))))

    try FileManager.default.removeItem(at: AppletBundle.buildFolder(for: id))
  }

  @Test func aBundleWrittenFromTheSameSourceIsCurrent() throws {
    let stale = try AppletBundle.isStale(record(for: source()), for: source())

    #expect(!stale)
  }

  @Test func anotherTheseusPathRewritesTheBundle() throws {
    #expect(try AppletBundle.isStale(record(for: source()), for: source(theseus: "/Users/beta/Applications/Theseus.app")))
  }

  @Test func anotherStubRewritesTheBundle() throws {
    var changed = try record(for: source())
    changed.stub = "00"

    #expect(try AppletBundle.isStale(changed, for: source()))
  }

  @Test func changedEntitlementsOrInfoRewriteTheBundle() throws {
    var entitlements = try record(for: source())
    entitlements.entitlements = "00"

    #expect(try AppletBundle.isStale(entitlements, for: source()))
    #expect(try AppletBundle.isStale(record(for: source()), for: source(name: "Garage")))
  }

  @Test func recordRoundTripsThroughBundleJSON() throws {
    let library = try temporaryFolder()
    let folder = try AppletBundle.createEntry(named: "Probe", in: library)
    let written = try record(for: source())
    let encoder = JSONEncoder()

    #expect(try AppletBundle.record(of: folder) == nil)

    try encoder.encode(written).write(to: AppletBundle.recordFile(in: AppletBundle.entry(of: folder)))

    #expect(try AppletBundle.record(of: folder) == written)
  }

  @Test func codeHashIsHex() throws {
    let hash = try AppletBundle.codeHash(of: stub)

    #expect(hash.count == 40)
    #expect(hash.allSatisfy { $0.isHexDigit })
  }

  @Test func slugsFoldNamesAndNumberClashes() {
    #expect(AppletBundle.slug("Home Inventory") { _ in false } == "home-inventory")
    #expect(AppletBundle.slug("  Café   Menü! ") { _ in false } == "cafe-menu")
    #expect(AppletBundle.slug("日本") { _ in false } == "applet")
    #expect(AppletBundle.slug("Probe") { ["probe", "probe-2"].contains($0) } == "probe-3")
    #expect(AppletBundle.slug(String(repeating: "a", count: 60)) { _ in false }.count == 40)
  }

  @Test func newEntryHoldsOnlyTheName() throws {
    let library = try temporaryFolder()
    let first = try AppletBundle.createEntry(named: "Probe", in: library)
    let second = try AppletBundle.createEntry(named: "Probe", in: library)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: LocalArtifact.manifestFile(in: first))) as? [String: String]

    #expect(first.path.hasSuffix("/probe/applet"))
    #expect(second.path.hasSuffix("/probe-2/applet"))
    #expect(manifest == ["name": "Probe"])
  }

  @Test func bundleNamesSkipAnotherAppletsBundle() throws {
    let folder = try temporaryFolder()
    let taken = folder.appending(path: "Probe.app/Contents", directoryHint: .isDirectory)

    #expect(AppletBundle.bundleURL(name: "Probe", id: "probe", in: folder).lastPathComponent == "Probe.app")

    try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
    try AppletBundle.info(source()).write(to: taken.appending(path: "Info.plist"))

    #expect(AppletBundle.bundleURL(name: "Probe", id: "probe", in: folder).lastPathComponent == "Probe.app")
    #expect(AppletBundle.bundleURL(name: "Probe", id: "probe-2", in: folder).lastPathComponent == "Probe 2.app")
    #expect(AppletBundle.bundleURL(name: "a/b:c", id: "x", in: folder).lastPathComponent == "a-b-c.app")
  }
}
