import Foundation
import Testing
@testable import TheseusCore

extension LibraryRegistry {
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

@Suite struct LibraryRegistryTests {
  private func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "LibraryRegistryTests-\(UUID().uuidString)", directoryHint: .isDirectory) }

  @Test func approvalFollowsTheEntry() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Tip Calc"}"#.utf8)
    var registry = LibraryRegistry()

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)

    registry.entries[folder.path] = LibraryRegistry.Entry(manifestHash: Library.Item.hash(manifest))
    #expect(registry.approval(of: folder, manifest: manifest) == .on)

    registry.entries[folder.path]?.enabled = false
    #expect(registry.approval(of: folder, manifest: manifest) == .off)
  }

  @Test func aManifestTheseusDidNotRecordIsUnapproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/tip-calc", directoryHint: .isDirectory)
    let approved = Data(#"{"name": "Tip Calc"}"#.utf8)
    let changed = Data(#"{"name": "Tip Calc", "capabilities": {"ask": {}}}"#.utf8)
    let registry = LibraryRegistry(entries: [folder.path: .init(enabled: false, manifestHash: Library.Item.hash(approved))])

    #expect(registry.approval(of: folder, manifest: changed) == .unapproved)
    #expect(registry.approval(of: folder, manifest: nil) == .unapproved)
    #expect(LibraryRegistry(entries: [folder.path: .init()]).approval(of: folder, manifest: approved) == .unapproved)
  }

  @Test func anUnknownCapabilityIsNeverApproved() {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    let manifest = Data(#"{"name": "Pantry", "capabilities": {"teleport": {}}}"#.utf8)
    let registry = LibraryRegistry(entries: [folder.path: .init(manifestHash: Library.Item.hash(manifest))])

    #expect(registry.approval(of: folder, manifest: manifest) == .unapproved)
  }

  /// An applet folder with a manifest and one Swift file, under a new temporary parent.
  private func itemFolder(manifest: String = #"{"name": "Pantry"}"#) throws -> (parent: URL, folder: URL) {
    let parent = temporaryFolder()
    let folder = parent.appending(path: "Pantry", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: "Views"), withIntermediateDirectories: true)
    try Data(manifest.utf8).write(to: folder.appending(path: Library.Item.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))
    return (parent, folder)
  }

  @Test func openingCoversExactlyTheManifestAndCompiledSources() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let snapshot = try AppletSnapshot(in: folder)
    let key = LibraryRegistry.key(for: folder)
    var registry = LibraryRegistry(entries: [key: .init(manifestHash: snapshot.check.hash)])
    #expect(registry.approval(of: folder) == .unapproved)

    registry.recordApproval(of: folder, manifestHash: snapshot.check.hash, grants: snapshot.check.grants, runHashes: snapshot.hashes, vouch: nil)
    #expect(registry.approval(of: folder) == .on)
    #expect(!registry.isVouched(folder))

    let main = folder.appending(path: "Main.swift")
    let added = folder.appending(path: "Views/Added.swift")
    try Data("struct Next {}".utf8).write(to: main)
    #expect(registry.approval(of: folder) == .unapproved)

    let staging = parent.appending(path: "Compiler")
    let staged = try snapshot.stage(in: staging)
    #expect(try staged.map { try Data(contentsOf: $0) } == [Data("struct Main {}".utf8)])

    try Data("struct Main {}".utf8).write(to: main)
    try Data().write(to: added)
    #expect(registry.approval(of: folder) == .unapproved)
    try FileManager.default.removeItem(at: added)
    #expect(registry.approval(of: folder) == .on)

    try FileManager.default.removeItem(at: main)
    #expect(registry.approval(of: folder) == .unapproved)
  }

  @Test func onlyTheUsersVouchLetsClaudeIn() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let manifest = try Library.Item.manifestData(in: folder)
    let grants = AppletGrants(declared: [:])
    var registry = LibraryRegistry()

    #expect(!registry.isVouched(folder))

    registry.recordApproval(of: folder, manifestHash: Library.Item.hash(manifest), grants: grants, runHashes: try Library.Item.sourceHashes(in: folder), vouch: nil)
    #expect(registry.approval(of: folder, manifest: manifest) == .on)
    #expect(!registry.isVouched(folder))
    #expect(!registry.vouchIsStale(folder))

    registry.recordApproval(of: folder, manifestHash: Library.Item.hash(manifest), grants: grants, runHashes: try Library.Item.sourceHashes(in: folder), vouch: try Library.Item.sourceHashes(in: folder))
    #expect(registry.isVouched(folder))
    #expect(registry.entries[LibraryRegistry.key(for: folder)]?.vouch?.keys.sorted() == ["Main.swift", "applet.json"])
  }

  @Test func verifiedWritesRequireBothVersionsAndNoAddedGrants() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let check = try ManifestCheck(folder: folder)
    let original = try Library.Item.sourceHashes(in: folder)
    let main = folder.appending(path: "Main.swift")
    let before = try Data(contentsOf: main)
    let after = Data("struct Main { var edited = 1 }".utf8)
    var registry = LibraryRegistry()
    registry.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, runHashes: original, vouch: original)

    try after.write(to: main)
    #expect(try !registry.verifyEdit(in: folder, file: main, original: nil, result: after))
    #expect(try !registry.verifyEdit(in: folder, file: main, original: Data("outside".utf8), result: after))
    #expect(try !registry.verifyEdit(in: folder, file: main, original: before, result: Data("unexpected".utf8)))
    #expect(!registry.isVouched(folder))
    #expect(registry.approval(of: folder) == .unapproved)

    let added = folder.appending(path: "Views/Added.swift")
    try Data().write(to: added)
    #expect(try !registry.verifyEdit(in: folder, file: main, original: before, result: after))
    try FileManager.default.removeItem(at: added)
    #expect(try registry.verifyEdit(in: folder, file: main, original: before, result: after))
    #expect(registry.isVouched(folder))
    #expect(registry.approval(of: folder) == .on)

    let manifest = folder.appending(path: Library.Item.appletManifest)
    let previous = try Data(contentsOf: manifest)
    let requesting = Data(#"{"name":"Pantry","capabilities":{"ask":{}}}"#.utf8)
    try requesting.write(to: manifest)
    #expect(try !registry.verifyEdit(in: folder, file: manifest, original: previous, result: requesting))
    #expect(registry.approval(of: folder) == .unapproved)
    #expect(!registry.isVouched(folder))
  }

  @Test func anOutsideEditEndsTheVouchUntilTheUserGivesItAgain() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    var registry = LibraryRegistry()
    registry.recordApproval(of: folder, manifestHash: "hash", grants: AppletGrants(declared: [:]), runHashes: try Library.Item.sourceHashes(in: folder), vouch: try Library.Item.sourceHashes(in: folder))

    try Data("struct Main { var changed = 1 }".utf8).write(to: folder.appending(path: "Main.swift"))
    #expect(!registry.isVouched(folder))
    #expect(registry.vouchIsStale(folder))

    registry.entries[LibraryRegistry.key(for: folder)]?.vouch = try Library.Item.sourceHashes(in: folder)
    #expect(registry.isVouched(folder))

    try Data("struct Added {}".utf8).write(to: folder.appending(path: "Views/Added.swift"))
    #expect(!registry.isVouched(folder))
  }

  @Test func verifiedNewFilesDoNotGrantClaudeControl() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let check = try ManifestCheck(folder: folder)
    var registry = LibraryRegistry()
    registry.recordApproval(of: folder, manifestHash: check.hash, grants: check.grants, runHashes: try Library.Item.sourceHashes(in: folder), vouch: nil)

    let added = folder.appending(path: "Views/Added.swift")
    let contents = Data("struct Added {}".utf8)
    try contents.write(to: added)
    #expect(try registry.verifyEdit(in: folder, file: added, original: nil, result: contents))
    #expect(!registry.isVouched(folder))
    #expect(registry.approval(of: folder) == .on)
  }

  @Test func everySpellingOfAFolderIsOneEntry() throws {
    let (parent, folder) = try itemFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let link = parent.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let manifest = try Library.Item.manifestData(in: folder)
    var registry = LibraryRegistry()
    registry.recordApproval(of: link, manifestHash: Library.Item.hash(manifest), grants: AppletGrants(declared: [:]), runHashes: try Library.Item.sourceHashes(in: link), vouch: try Library.Item.sourceHashes(in: link))

    let caseSensitive = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true
    let spellings = [folder, link, folder.appending(path: "Views/..", directoryHint: .isDirectory)] + (caseSensitive ? [] : [parent.appending(path: "pantry")])

    #expect(registry.entries.count == 1)
    #expect(registry.entries.values.first?.vouch?.keys.sorted() == ["Main.swift", "applet.json"])

    for spelling in spellings {
      #expect(LibraryRegistry.key(for: spelling) == Library.Item.canonicalFolder(folder).path)
      #expect(registry.approval(of: spelling, manifest: manifest) == .on)
      #expect(registry.isVouched(spelling))
      #expect(Library.Item.id(for: spelling) == Library.Item.id(for: folder))
    }
  }

  @Test func anApprovalRecordsWhatItCovered() throws {
    let folder = URL(filePath: "/tmp/project/artifacts/pantry", directoryHint: .isDirectory)
    var registry = LibraryRegistry(entries: [folder.path: .init()])
    #expect(registry.entries[folder.path]?.approved == nil)

    let grants = AppletGrants(declared: ["ask": .init()])
    registry.recordApproval(of: folder, manifestHash: "hash", grants: grants, runHashes: nil, vouch: nil)
    #expect(registry.entries[folder.path]?.approved == LibraryRegistry.Approved(grants))
    #expect(registry.entries[folder.path]?.approved?.capabilities == [.ask])

    let library = temporaryFolder()
    let file = LibraryRegistry.file(in: library)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try file.write(registry)
    #expect(try file.read() == registry)
  }

  @Test func whatAChangedManifestAdds() {
    let approved = LibraryRegistry.Approved(AppletGrants(declared: ["ask": .init()]))

    #expect(approved.added(in: AppletGrants(declared: [:])).isEmpty)
    #expect(approved.added(in: AppletGrants(declared: ["ask": .init()])).isEmpty)
    #expect(LibraryRegistry.Approved(AppletGrants(declared: [:])).added(in: AppletGrants(declared: ["ask": .init()])) == [.ask])
  }

  @Test func aRetiredCapabilityKeepsAnAppletFromOpening() throws {
    let grants = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name": "Pantry", "capabilities": {"internet": {}}}"#.utf8)).grants

    #expect(grants.capabilities.isEmpty)
    #expect(grants.unknown == ["internet"])
  }

  @Test func capabilitiesKeepTheirNamesInManifests() {
    #expect(AppletCapability.allCases.map(\.rawValue) == ["ask"])
  }

  @Test func grantsAllowOnlyWhatTheManifestDeclares() throws {
    let declared = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name": "Snippets", "capabilities": {"ask": {}, "teleport": {}}}"#.utf8)).grants
    let bare = try JSONDecoder().decode(Library.Item.Manifest.self, from: Data(#"{"name": "Tip Calc"}"#.utf8)).grants

    #expect(declared.capabilities == [.ask])
    #expect(declared.unknown == ["teleport"])
    #expect(bare.capabilities.isEmpty)
    #expect(bare.unknown.isEmpty)
  }

  @Test @MainActor func theDecisionsReadTheManifestOnEveryCall() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "artifact", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let manifest = Data(#"{"name": "Probe"}"#.utf8)

    try manifest.write(to: folder.appending(path: Library.Item.appletManifest))
    try LibraryRegistry.file(in: library).write(LibraryRegistry(entries: [LibraryRegistry.key(for: folder): .init(manifestHash: Library.Item.hash(manifest), runHashes: try Library.Item.sourceHashes(in: folder))]))

    let decisions = AppletDecisions(directory: library)

    #expect(decisions.approval(of: folder) == .on)
    #expect(decisions.mayServe(folder))

    try Data(#"{"name": "Probe", "capabilities": {"ask": {}}}"#.utf8).write(to: Library.Item.manifestFile(in: folder))
    #expect(decisions.approval(of: folder) == .unapproved)
    #expect(!decisions.mayServe(folder))
  }

  @Test func theFileKeepsTheRegistry() throws {
    let library = temporaryFolder()
    let file = LibraryRegistry.file(in: library)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    #expect(try file.read() == nil)

    let registry = LibraryRegistry(entries: ["/a/b": LibraryRegistry.Entry(asked: .init(day: "2026-12-21", count: 3))])

    try file.write(registry)
    #expect(try file.read() == registry)
  }

  /// A missing file holds no decision, so it approves nothing; a file that does not read denies every query until it reads again.
  @Test @MainActor func aMissingRegistryApprovesNothingAndABrokenOneDeniesEverything() throws {
    let library = temporaryFolder()
    let folder = library.appending(path: "artifact", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"name": "Probe"}"#.utf8).write(to: folder.appending(path: Library.Item.appletManifest))
    try Data("struct Main {}".utf8).write(to: folder.appending(path: "Main.swift"))

    let missing = AppletDecisions(directory: library)
    #expect(missing.readable == LibraryRegistry())
    #expect(missing.approval(of: folder) == .unapproved)
    #expect(!missing.mayServe(folder))
    #expect(missing.notice == nil)

    let file = LibraryRegistry.file(in: library)
    var registry = LibraryRegistry()
    registry.recordApproval(of: folder, manifestHash: Library.Item.hash(try Library.Item.manifestData(in: folder)), grants: AppletGrants(declared: [:]), runHashes: try Library.Item.sourceHashes(in: folder), vouch: try Library.Item.sourceHashes(in: folder))
    try file.write(registry)

    let decisions = AppletDecisions(directory: library)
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

  /// A web artifact folder: a manifest, an index.html and, when asked, a Swift file, under a new temporary parent.
  private func pageFolder(manifest: String = #"{"name": "Board"}"#) throws -> (parent: URL, folder: URL) {
    let parent = temporaryFolder()
    let folder = parent.appending(path: "Board", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(manifest.utf8).write(to: Library.Item.manifestFile(in: folder))
    try Data("<p>Board</p>".utf8).write(to: folder.appending(path: "index.html"))
    return (parent, folder)
  }

  @Test func aPageIsServedOnlyFromAPlainFolderOfItsOwn() throws {
    let (parent, folder) = try pageFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let link = parent.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

    #expect(LibraryRegistry().mayServe(folder, as: .page) == folder.resolvingSymlinksInPath().standardizedFileURL)
    #expect(LibraryRegistry().mayServe(link, as: .page) == folder.resolvingSymlinksInPath().standardizedFileURL)

    let (asking, askingFolder) = try pageFolder(manifest: #"{"name": "Board", "capabilities": {"ask": {}}}"#)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: asking) } }
    #expect(LibraryRegistry().mayServe(askingFolder, as: .page) == nil)

    // An index.html that points outside the folder is not the folder's page.
    let outside = parent.appending(path: "outside.html")
    try Data("<p>Outside</p>".utf8).write(to: outside)
    try FileManager.default.removeItem(at: folder.appending(path: "index.html"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "index.html"), withDestinationURL: outside)
    #expect(LibraryRegistry().mayServe(folder, as: .page) == nil)
  }

  /// A folder recorded as an applet is the user's, so its page needs the user's vouch and an approval that is on.
  @Test func aRecordedFoldersPageNeedsTheVouchAndAnApprovalThatIsOn() throws {
    let (parent, folder) = try pageFolder()
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }

    let hash = Library.Item.hash(try Library.Item.manifestData(in: folder))
    var registry = LibraryRegistry()
    registry.recordApproval(of: folder, manifestHash: hash, grants: AppletGrants(declared: [:]), runHashes: nil, vouch: nil)
    #expect(registry.mayServe(folder, as: .page) == nil)

    registry.recordApproval(of: folder, manifestHash: hash, grants: AppletGrants(declared: [:]), runHashes: try Library.Item.sourceHashes(in: folder), vouch: try Library.Item.sourceHashes(in: folder))
    #expect(registry.mayServe(folder, as: .page) != nil)

    registry.entries[LibraryRegistry.key(for: folder)]?.enabled = false
    #expect(registry.mayServe(folder, as: .page) == nil)
  }

  @Test func askAllowsFiftyCallsAnAppletADay() {
    let pantry = URL(filePath: "/tmp/apps/pantry", directoryHint: .isDirectory)
    let timers = URL(filePath: "/tmp/apps/timers", directoryHint: .isDirectory)
    let morning = Date(timeIntervalSince1970: 1_800_000_000)
    let tomorrow = morning.addingTimeInterval(86_400)
    var registry = LibraryRegistry(entries: [LibraryRegistry.key(for: pantry): .init(), LibraryRegistry.key(for: timers): .init()])

    let spent = (0..<LibraryRegistry.dailyAsks).map { _ in registry.spendAsk(by: pantry, on: morning) }
    let fiftyFirst = registry.spendAsk(by: pantry, on: morning)
    let otherApplet = registry.spendAsk(by: timers, on: morning)
    let nextDay = registry.spendAsk(by: pantry, on: tomorrow)
    let unknown = registry.spendAsk(by: URL(filePath: "/tmp/apps/unknown", directoryHint: .isDirectory), on: morning)

    #expect(spent.allSatisfy { $0 == .counted })
    #expect(fiftyFirst == .spent)
    #expect(otherApplet == .counted)
    #expect(nextDay == .counted)
    #expect(unknown == .unrecorded)
    #expect(registry.entries[LibraryRegistry.key(for: pantry)]?.asked?.count == 1)
  }

  /// A refused ask is decided on the registry as last read and writes nothing; an unreadable registry throws.
  @Test @MainActor func aRefusedAskLeavesTheRegistryFileAlone() throws {
    let library = temporaryFolder()
    let pantry = library.appending(path: "pantry", directoryHint: .isDirectory)
    let timers = library.appending(path: "timers", directoryHint: .isDirectory)
    let morning = Date(timeIntervalSince1970: 1_800_000_000)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    var registry = LibraryRegistry(entries: [LibraryRegistry.key(for: pantry): .init(), LibraryRegistry.key(for: timers): .init()])

    for _ in 0..<LibraryRegistry.dailyAsks { _ = registry.spendAsk(by: pantry, on: morning) }

    let file = LibraryRegistry.file(in: library)
    try file.write(registry)
    let before = try Data(contentsOf: file.url)
    let decisions = AppletDecisions(directory: library)

    #expect(try decisions.askOutcome(by: pantry, on: morning) == .spent)
    #expect(try decisions.askOutcome(by: library.appending(path: "unknown", directoryHint: .isDirectory), on: morning) == .unrecorded)
    #expect(try decisions.askOutcome(by: timers, on: morning) == .counted)
    #expect(try decisions.askOutcome(by: timers, on: morning) == .counted)
    #expect(try Data(contentsOf: file.url) == before)

    try Data("{ broken".utf8).write(to: file.url)
    decisions.refresh()
    #expect(throws: ToolFailure.self) { try decisions.askOutcome(by: timers, on: morning) }
  }
}
