import Foundation
import Testing
@testable import TheseusCore

extension ArtifactRegistry {
  /// The approval of manifest bytes, which pass as no check when they do not decode, as `AppletDecisions` asks for it.
  func approval(of folder: URL, manifest: Data?) -> AppletApproval {
    guard let manifest else { return approval(of: folder, check: nil) }

    do {
      return approval(of: folder, check: try ManifestCheck(data: manifest))
    } catch {
      return approval(of: folder, check: nil)
    }
  }
}

@Suite struct ArtifactRegistryTests {
  private func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "ArtifactRegistryTests-\(UUID().uuidString)", directoryHint: .isDirectory) }

  @Test func approvalFollowsTheEntry() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Tip Calc"}"#.utf8)
    var registry = ArtifactRegistry()

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)

    registry.artifacts[folder.path] = ArtifactRegistry.Entry(manifestHash: LocalArtifact.hash(manifest))
    #expect(registry.approval(of: folder, manifest: manifest) == .on)

    registry.artifacts[folder.path]?.enabled = false
    #expect(registry.approval(of: folder, manifest: manifest) == .off)
  }

  @Test func aManifestTheseusDidNotRecordIsUnapproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let approved = Data(#"{"name": "Tip Calc"}"#.utf8)
    let changed = Data(#"{"name": "Tip Calc", "capabilities": {"ask": {}}}"#.utf8)
    let registry = ArtifactRegistry(artifacts: [folder.path: .init(enabled: false, manifestHash: LocalArtifact.hash(approved))])

    #expect(registry.approval(of: folder, manifest: changed) == .unapproved)
    #expect(registry.approval(of: folder, manifest: nil) == .unapproved)
    #expect(ArtifactRegistry(artifacts: [folder.path: .init()]).approval(of: folder, manifest: approved) == .unapproved)
  }

  @Test func anUnknownCapabilityIsNeverApproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Pantry", "capabilities": {"teleport": {}}}"#.utf8)
    let registry = ArtifactRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(manifest))])

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)
  }

  /// An applet folder with a manifest and one Swift file, under a new temporary parent.
  private func artifactFolder(manifest: String = #"{"name": "Pantry"}"#) throws -> (parent: URL, folder: URL) {
    let parent = temporaryFolder()
    let folder = parent.appending(path: "Pantry", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: "Views"), withIntermediateDirectories: true)
    try Data(manifest.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    return (parent, folder)
  }

  @Test func onlyTheUsersVouchLetsClaudeIn() throws {
    let (parent, folder) = try artifactFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let manifest = try LocalArtifact.manifestData(in: folder)
    let grants = AppletGrants(declared: [:])
    var registry = ArtifactRegistry()

    #expect(!registry.isVouched(folder))

    registry.recordApproval(of: folder, manifestHash: LocalArtifact.hash(manifest), grants: grants, vouch: nil)
    #expect(registry.approval(of: folder, manifest: manifest) == .on)
    #expect(!registry.isVouched(folder))
    #expect(!registry.vouchIsStale(folder))

    registry.recordApproval(of: folder, manifestHash: LocalArtifact.hash(manifest), grants: grants, vouch: try LocalArtifact.sourceHashes(in: folder))
    #expect(registry.isVouched(folder))
    #expect(registry.artifacts[ArtifactRegistry.key(for: folder)]?.vouch?.keys.sorted() == ["Main.swift", "applet.json"])
  }

  @Test func anAppletFromALinkIsApprovedAndVouchedForLikeAnyFolder() throws {
    let library = temporaryFolder()
    let entry = library.appending(path: "0123456789abcdef", directoryHint: .isDirectory)
    let folder = entry.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try Data(#"{"name": "Pantry", "capabilities": {"ask": {}}}"#.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    try AppletSource(address: "theseus://github.com/someone/applets", ref: nil, commit: String(repeating: "ab", count: 20)).write(in: entry)
    #expect(try AppletSource.read(appletFolder: folder, library: library) != nil)

    let check = try ManifestCheck(folder: folder)
    var registry = ArtifactRegistry()

    registry.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, vouch: try LocalArtifact.sourceHashes(in: folder))
    #expect(registry.approval(of: folder, check: check) == .on)
    #expect(registry.isVouched(folder))
  }

  @Test func anOutsideEditEndsTheVouchUntilTheUserGivesItAgain() throws {
    let (parent, folder) = try artifactFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    var registry = ArtifactRegistry()
    registry.recordApproval(of: folder, manifestHash: "hash", grants: AppletGrants(declared: [:]), vouch: try LocalArtifact.sourceHashes(in: folder))

    try Data("struct Main { var changed = 1 }".utf8).write(to: folder.appending(path: "Main.swift"))
    #expect(!registry.isVouched(folder))
    #expect(registry.vouchIsStale(folder))

    registry.artifacts[ArtifactRegistry.key(for: folder)]?.vouch = try LocalArtifact.sourceHashes(in: folder)
    #expect(registry.isVouched(folder))

    try Data("struct Added {}".utf8).write(to: folder.appending(path: "Views/Added.swift"))
    #expect(!registry.isVouched(folder))
  }

  @Test func aWriteByClaudeKeepsTheVouchCurrent() throws {
    let (parent, folder) = try artifactFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    var registry = ArtifactRegistry()
    registry.recordApproval(of: folder, manifestHash: "hash", grants: AppletGrants(declared: [:]), vouch: try LocalArtifact.sourceHashes(in: folder))

    let added = folder.appending(path: "Views/Added.swift")
    try Data("struct Added {}".utf8).write(to: added)
    #expect(registry.vouchForWrite(of: added) == [ArtifactRegistry.key(for: folder)])
    #expect(registry.isVouched(folder))

    // A data file and an outside edit to another source are not Claude's write of a source.
    try Data("[]".utf8).write(to: folder.appending(path: "notes.json"))
    #expect(registry.vouchForWrite(of: folder.appending(path: "notes.json")).isEmpty)
    try Data("struct Main { var outside = 1 }".utf8).write(to: folder.appending(path: "Main.swift"))
    try Data("struct Added { var mine = 1 }".utf8).write(to: added)
    registry.vouchForWrite(of: added)
    #expect(!registry.isVouched(folder))

    var unvouched = ArtifactRegistry()
    unvouched.recordApproval(of: folder, manifestHash: "hash", grants: AppletGrants(declared: [:]), vouch: nil)
    #expect(unvouched.vouchForWrite(of: added).isEmpty)
    #expect(unvouched.artifacts[ArtifactRegistry.key(for: folder)]?.vouch == nil)
  }

  @Test func everySpellingOfAFolderIsOneEntry() throws {
    let (parent, folder) = try artifactFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let link = parent.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let manifest = try LocalArtifact.manifestData(in: folder)
    var registry = ArtifactRegistry()
    registry.recordApproval(of: link, manifestHash: LocalArtifact.hash(manifest), grants: AppletGrants(declared: [:]), vouch: try LocalArtifact.sourceHashes(in: link))

    let caseSensitive = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true
    let spellings = [folder, link, folder.appending(path: "Views/..", directoryHint: .isDirectory)] + (caseSensitive ? [] : [parent.appending(path: "pantry")])

    #expect(registry.artifacts.count == 1)
    #expect(registry.artifacts.values.first?.vouch?.keys.sorted() == ["Main.swift", "applet.json"])

    for spelling in spellings {
      #expect(ArtifactRegistry.key(for: spelling) == LocalArtifact.canonicalFolder(folder).path)
      #expect(registry.approval(of: spelling, manifest: manifest) == .on)
      #expect(registry.isVouched(spelling))
      #expect(LocalArtifact.id(for: spelling) == LocalArtifact.id(for: folder))
    }
  }

  @Test func anApprovalRecordsWhatItCovered() throws {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    var registry = ArtifactRegistry(artifacts: [folder.path: .init()])
    #expect(registry.artifacts[folder.path]?.approved == nil)

    let grants = AppletGrants(declared: ["fetch": .init(hosts: ["api.example.com"]), "open": .init()])
    registry.recordApproval(of: folder, manifestHash: "hash", grants: grants, vouch: nil)
    #expect(registry.artifacts[folder.path]?.approved == ArtifactRegistry.Approved(grants))
    #expect(registry.artifacts[folder.path]?.approved?.capabilities == [.fetch, .open])
    #expect(registry.artifacts[folder.path]?.approved?.hosts == ["api.example.com"])

    let library = temporaryFolder()
    let file = ArtifactRegistry.file(in: library)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try file.write(registry)
    #expect(try file.read() == registry)
  }

  @Test func whatAChangedManifestAdds() {
    let approved = ArtifactRegistry.Approved(AppletGrants(declared: ["fetch": .init(hosts: ["api.example.com", "cdn.example.com"]), "open": .init()]))

    #expect(approved.added(in: AppletGrants(declared: [:])).isEmpty)
    #expect(approved.added(in: AppletGrants(declared: ["open": .init()])).isEmpty)
    #expect(approved.added(in: AppletGrants(declared: ["fetch": .init(hosts: ["cdn.example.com"])])).isEmpty)
    #expect(approved.added(in: AppletGrants(declared: ["fetch": .init(hosts: ["api.example.com", "evil.example"])])) == [.fetch])
    #expect(approved.added(in: AppletGrants(declared: ["open": .init(), "ask": .init()])) == [.ask])
    #expect(ArtifactRegistry.Approved(AppletGrants(declared: [:])).added(in: AppletGrants(declared: ["fetch": .init(hosts: ["api.example.com"])])) == [.fetch])
  }

  @Test func fetchGrantsItsHosts() throws {
    let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Pantry", "capabilities": {"fetch": {"hosts": ["api.example.com", "*.cdn.example"]}}}"#.utf8)).grants

    #expect(grants.capabilities == [.fetch])
    #expect(grants.hosts == ["api.example.com", "*.cdn.example"])
  }

  @Test func capabilitiesKeepTheirNamesInManifests() {
    #expect(AppletCapability.allCases.map(\.rawValue) == ["open", "fetch", "ask"])
  }

  @Test func grantsAllowOnlyWhatTheManifestDeclares() throws {
    let declared = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Snippets", "capabilities": {"ask": {}, "teleport": {}}}"#.utf8)).grants
    let bare = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: Data(#"{"name": "Tip Calc"}"#.utf8)).grants

    #expect(declared.capabilities == [.ask])
    #expect(declared.unknown == ["teleport"])
    #expect(declared.allows(.ask))
    #expect(declared.allows(nil))
    #expect(!bare.allows(.ask))
    #expect(bare.allows(nil))
    #expect(bare.unknown.isEmpty)
  }

  @Test @MainActor func theDecisionsReadTheManifestOnEveryCall() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "artifact", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let manifest = Data(#"{"name": "Probe"}"#.utf8)

    try manifest.write(to: folder.appending(path: LocalArtifact.appletManifest))
    try ArtifactRegistry.file(in: library).write(ArtifactRegistry(artifacts: [ArtifactRegistry.key(for: folder): .init(manifestHash: LocalArtifact.hash(manifest))]))

    let decisions = AppletDecisions(library: library)

    #expect(decisions.approval(of: folder) == .on)
    #expect(decisions.mayServe(folder))

    try Data(#"{"name": "Probe", "capabilities": {"ask": {}}}"#.utf8).write(to: LocalArtifact.manifestFile(in: folder))
    #expect(decisions.approval(of: folder) == .unapproved)
    #expect(!decisions.mayServe(folder))
  }

  @Test func theFileKeepsTheRegistry() throws {
    let library = temporaryFolder()
    let file = ArtifactRegistry.file(in: library)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    #expect(try file.read() == nil)

    let registry = ArtifactRegistry(artifacts: ["/a/b": ArtifactRegistry.Entry(lists: [.init(id: "Bills", title: "Bills", systemImage: "list.bullet")], asked: .init(day: "2026-12-21", count: 3))])

    try file.write(registry)
    #expect(try file.read() == registry)
  }

  /// A missing file holds no decision, so it approves nothing; a file that does not read denies every query until it reads again.
  @Test @MainActor func aMissingRegistryApprovesNothingAndABrokenOneDeniesEverything() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "artifact", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name": "Probe"}"#.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))

    let missing = AppletDecisions(library: library)
    #expect(missing.readable == ArtifactRegistry())
    #expect(missing.approval(of: folder) == .unapproved)
    #expect(!missing.mayServe(folder))
    #expect(missing.notice == nil)

    let file = ArtifactRegistry.file(in: library)
    var registry = ArtifactRegistry()
    registry.recordApproval(of: folder, manifestHash: LocalArtifact.hash(try LocalArtifact.manifestData(in: folder)), grants: AppletGrants(declared: [:]), vouch: try LocalArtifact.sourceHashes(in: folder))
    try file.write(registry)

    let decisions = AppletDecisions(library: library)
    #expect(decisions.mayServe(folder))
    #expect(decisions.readable?.isVouched(folder) == true)

    try Data("{ broken".utf8).write(to: file.url)
    #expect(!decisions.refresh())
    #expect(decisions.readable == nil)
    #expect(decisions.approval(of: folder) == .off)
    #expect(!decisions.mayServe(folder))
    #expect(decisions.notice != nil)

    try file.write(registry)
    #expect(decisions.refresh())
    #expect(decisions.mayServe(folder))
    #expect(decisions.notice == nil)
  }

  /// Theseus and its agent each hold the registry, so one sees what the other saved without being told, and neither's save drops the
  /// other's.
  @Test @MainActor func twoHoldersShareOneFile() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "home/applet", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name": "Home"}"#.utf8).write(to: folder.appending(path: LocalArtifact.appletManifest))

    let theseus = AppletDecisions(library: library)
    let agent = AppletDecisions(library: library)
    let key = ArtifactRegistry.key(for: folder)

    #expect(!theseus.mayServe(folder))
    #expect(agent.edit { $0.artifacts[key, default: .init()].granted = [:] })
    #expect(theseus.mayServe(folder))

    #expect(theseus.edit { $0.artifacts[key]?.vouch = ["applet.json": "hash"] })
    #expect(agent.edit { $0.artifacts[key]?.asked = .init(day: "2026-12-23", count: 1) })
    #expect(theseus.readable?.artifacts[key] == ArtifactRegistry.Entry(vouch: ["applet.json": "hash"], granted: [:], asked: .init(day: "2026-12-23", count: 1)))

    #expect(theseus.edit { $0.artifacts[key]?.enabled = false })
    #expect(!agent.mayServe(folder))
  }

  /// A web artifact folder: a manifest, an index.html and, when asked, a Swift file, under a new temporary parent.
  private func pageFolder(manifest: String = #"{"name": "Board"}"#) throws -> (parent: URL, folder: URL) {
    let parent = temporaryFolder()
    let folder = parent.appending(path: "Board", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(manifest.utf8).write(to: LocalArtifact.manifestFile(in: folder))
    try Data("<p>Board</p>".utf8).write(to: folder.appending(path: "index.html"))
    return (parent, folder)
  }

  @Test func aPageIsServedOnlyFromAPlainFolderOfItsOwn() throws {
    let (parent, folder) = try pageFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let link = parent.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

    #expect(ArtifactRegistry().mayServe(folder, as: .page) == folder.resolvingSymlinksInPath().standardizedFileURL)
    #expect(ArtifactRegistry().mayServe(link, as: .page) == folder.resolvingSymlinksInPath().standardizedFileURL)

    let (asking, askingFolder) = try pageFolder(manifest: #"{"name": "Board", "capabilities": {"open": {}}}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: asking) } }
    #expect(ArtifactRegistry().mayServe(askingFolder, as: .page) == nil)

    // An index.html that points outside the folder is not the folder's page.
    let outside = parent.appending(path: "outside.html")
    try Data("<p>Outside</p>".utf8).write(to: outside)
    try FileManager.default.removeItem(at: folder.appending(path: "index.html"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "index.html"), withDestinationURL: outside)
    #expect(ArtifactRegistry().mayServe(folder, as: .page) == nil)
  }

  /// A folder recorded as an applet is the user's, so its page needs the user's vouch and an approval that is on.
  @Test func aRecordedFoldersPageNeedsTheVouchAndAnApprovalThatIsOn() throws {
    let (parent, folder) = try pageFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let hash = LocalArtifact.hash(try LocalArtifact.manifestData(in: folder))
    var registry = ArtifactRegistry()
    registry.recordApproval(of: folder, manifestHash: hash, grants: AppletGrants(declared: [:]), vouch: nil)
    #expect(registry.mayServe(folder, as: .page) == nil)

    registry.recordApproval(of: folder, manifestHash: hash, grants: AppletGrants(declared: [:]), vouch: try LocalArtifact.sourceHashes(in: folder))
    #expect(registry.mayServe(folder, as: .page) != nil)

    registry.artifacts[ArtifactRegistry.key(for: folder)]?.enabled = false
    #expect(registry.mayServe(folder, as: .page) == nil)
  }

  @Test func askAllowsFiftyCallsAnAppletADay() {
    let pantry = URL(filePath: "/tmp/apps/pantry", directoryHint: .isDirectory)
    let timers = URL(filePath: "/tmp/apps/timers", directoryHint: .isDirectory)
    let morning = Date(timeIntervalSince1970: 1_800_000_000)
    let tomorrow = morning.addingTimeInterval(86_400)
    var registry = ArtifactRegistry(artifacts: [ArtifactRegistry.key(for: pantry): .init(), ArtifactRegistry.key(for: timers): .init()])

    let spent = (0..<ArtifactRegistry.dailyAsks).map { _ in registry.spendAsk(by: pantry, on: morning) }
    let fiftyFirst = registry.spendAsk(by: pantry, on: morning)
    let otherApplet = registry.spendAsk(by: timers, on: morning)
    let nextDay = registry.spendAsk(by: pantry, on: tomorrow)
    let unknown = registry.spendAsk(by: URL(filePath: "/tmp/apps/unknown", directoryHint: .isDirectory), on: morning)

    #expect(spent.allSatisfy { $0 == .counted })
    #expect(fiftyFirst == .spent)
    #expect(otherApplet == .counted)
    #expect(nextDay == .counted)
    #expect(unknown == .unrecorded)
    #expect(registry.artifacts[ArtifactRegistry.key(for: pantry)]?.asked?.count == 1)
  }

  /// A refused ask is decided on the registry as last read and writes nothing; an unreadable registry throws.
  @Test @MainActor func aRefusedAskLeavesTheRegistryFileAlone() throws {
    let library = temporaryFolder()
    let pantry = library.appending(path: "pantry", directoryHint: .isDirectory)
    let timers = library.appending(path: "timers", directoryHint: .isDirectory)
    let morning = Date(timeIntervalSince1970: 1_800_000_000)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    var registry = ArtifactRegistry(artifacts: [ArtifactRegistry.key(for: pantry): .init(), ArtifactRegistry.key(for: timers): .init()])

    for _ in 0..<ArtifactRegistry.dailyAsks { _ = registry.spendAsk(by: pantry, on: morning) }

    let file = ArtifactRegistry.file(in: library)
    try file.write(registry)
    let before = try Data(contentsOf: file.url)
    let decisions = AppletDecisions(library: library)

    #expect(try decisions.askOutcome(by: pantry, on: morning) == .spent)
    #expect(try decisions.askOutcome(by: library.appending(path: "unknown", directoryHint: .isDirectory), on: morning) == .unrecorded)
    #expect(try decisions.askOutcome(by: timers, on: morning) == .counted)
    #expect(try decisions.askOutcome(by: timers, on: morning) == .counted)
    #expect(try Data(contentsOf: file.url) == before)

    try Data("{ broken".utf8).write(to: file.url)
    decisions.refresh()
    #expect(throws: ToolFailure.self) { try decisions.askOutcome(by: timers, on: morning) }
  }

  @Test func aRegistryWrittenWithItsOwnMountTypeStillReads() throws {
    let written = Data(#"{"artifacts":{"/a/b":{"enabled":true,"lists":[{"id":"Bills","title":"Bills","systemImage":"list.bullet"}],"manifestHash":"abc"}}}"#.utf8)
    let registry = try JSONDecoder().decode(ArtifactRegistry.self, from: written)

    #expect(registry.artifacts["/a/b"]?.lists == [Mount(id: "Bills", title: "Bills", systemImage: "list.bullet")])
    #expect(registry.artifacts["/a/b"]?.manifestHash == "abc")
  }

  @Test func libraryEntriesAreTheVisibleFolders() throws {
    let parent = temporaryFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    #expect(AppletSources.folders(in: parent).isEmpty)

    for name in ["tip-calc", "Serving 10", "serving-2", ".hidden"] { try FileManager.default.createDirectory(at: parent.appending(path: name), withIntermediateDirectories: true) }

    try Data().write(to: parent.appending(path: "registry.json"))

    #expect(AppletSources.folders(in: parent).map(\.lastPathComponent) == ["Serving 10", "serving-2", "tip-calc"])
  }

  @Test func aDockAppletKeepsRunningWithItsOldGrantsWhenItsManifestAsksForMore() throws {
    let folder = URL(filePath: "/tmp/library/inventory/app", directoryHint: .isDirectory)
    let before = Data(#"{"name": "Inventory", "capabilities": {"fetch": {"hosts": ["api.example.com"]}}}"#.utf8)
    let after = Data(#"{"name": "Stuff", "capabilities": {"fetch": {"hosts": ["api.example.com", "images.example.com"]}, "ask": {}}}"#.utf8)
    let registry = ArtifactRegistry(artifacts: [folder.path: .init(manifestHash: LocalArtifact.hash(before), granted: ["fetch": .init(hosts: ["api.example.com"])])])
    let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: after)

    #expect(registry.approval(of: folder, manifest: after) == .on)
    #expect(registry.approval(of: folder, manifest: Data("{".utf8)) == .unapproved)

    let grants = try #require(registry.appletGrants(of: folder, manifest: manifest))
    #expect(grants.capabilities == [.fetch])
    #expect(grants.hosts == ["api.example.com"])

    let pending = registry.pendingGrants(of: folder, manifest: manifest)
    #expect(Set(pending.keys) == ["fetch", "ask"])
    #expect(pending["fetch"]?.hosts == ["images.example.com"])
  }

  @Test func aCapabilityAnAppletDropsIsNoLongerGranted() throws {
    let folder = URL(filePath: "/tmp/library/inventory/app", directoryHint: .isDirectory)
    let registry = ArtifactRegistry(artifacts: [folder.path: .init(granted: ["ask": .init(), "fetch": .init(hosts: ["api.example.com"])])])
    let manifest = LocalArtifact.Manifest(name: "Inventory", capabilities: ["fetch": .init(hosts: [])])

    #expect(registry.appletGrants(of: folder, manifest: manifest)?.capabilities == [.fetch])
    #expect(registry.appletGrants(of: folder, manifest: manifest)?.hosts == [])
    #expect(registry.pendingGrants(of: folder, manifest: manifest).isEmpty)
  }

  @Test func anAppletNotInTheDockHasNoDockGrants() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let registry = ArtifactRegistry(artifacts: [folder.path: .init()])
    let manifest = LocalArtifact.Manifest(name: "Pantry", capabilities: ["ask": .init()])

    #expect(registry.appletGrants(of: folder, manifest: manifest) == nil)
    #expect(registry.pendingGrants(of: folder, manifest: manifest).isEmpty)
  }
}
