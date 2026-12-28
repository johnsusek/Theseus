import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct AppletBuildTests {
  private func folder(_ files: [String: String]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    for (path, text) in files {
      let file = folder.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    return folder
  }

  private let main = "import TheseusAppletKit\n\nstruct Main: Applet {\n  init() {}\n}\n"

  @Test func sourcesIncludeSubfoldersInPathOrderButNotBuildOutput() throws {
    let folder = try folder(["Main.swift": main, "Shared/Row.swift": "", "Shared/Deep/Cell.swift": "", "data/Kept.swift": "", "build/Old.swift": "", "README.md": ""])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let root = folder.standardizedFileURL.path
    #expect(AppletSources.files(in: folder).map { String($0.path.dropFirst(root.count + 1)) } == ["Main.swift", "Shared/Deep/Cell.swift", "Shared/Row.swift", "data/Kept.swift"])
  }

  @Test func theDigestChangesWithAFile() throws {
    let folder = try folder(["Main.swift": main, "applet.json": #"{"name":"Board"}"#])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let before = try Library.Item.sourceHashes(in: folder)
    try Data((main + "// more\n").utf8).write(to: folder.appending(path: "Main.swift"))

    #expect(try Library.Item.sourceHashes(in: folder) != before)
  }

  @Test func moduleNamesAreIdentifiers() {
    #expect(AppletSources.moduleName(id: "serving-scaler", generation: 3) == "Applet_serving_scaler_3")
    #expect(AppletSources.moduleName(id: "Café 2", generation: 12) == "Applet_Caf__2_12")
  }

  @Test func addressesNameTheAppletAndItsMount() throws {
    let address = MountAddress(applet: "0a1b2c3d", mount: "Scaler Tab")

    #expect(address.url.absoluteString == "mount://0a1b2c3d/Scaler%20Tab")
    #expect(MountAddress(address.url.absoluteString) == address)
    #expect(MountAddress("artifact://0a1b2c3d/") == nil)
    #expect(MountAddress("mount://not-hex/tab") == nil)
    #expect(ViewerItems.pageId(address.url) == "page:mount://0a1b2c3d/Scaler%20Tab")
    #expect(ViewerItems.pageId(MountAddress(applet: "0a1b2c3d", mount: "Other").url) != ViewerItems.pageId(address.url))
  }

  @Test(arguments: ["", "notes", "a/b%2F"])
  func mountAddressesDecodeOnce(mount: String) {
    let address = MountAddress(applet: "ff00", mount: mount)
    #expect(MountAddress(address.url.absoluteString) == address)
  }

  @Test func anAppletOpensAtItsFirstTab() throws {
    let folder = try folder(["Main.swift": main, "applet.json": "{\"name\": \"Board\"}"])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let applet = try Library.Item.read(folder)
    #expect(MountAddress(applet.url.absoluteString) == MountAddress(applet: applet.id))
  }

  @Test(arguments: ["plain", "foo%2Fbar", "90%", "foo/bar"])
  func modPaneAddressesDecodeOnce(pane: String) {
    let address = ModAddress(plugin: "tools", pane: pane)
    #expect(ModAddress(address.url.absoluteString) == address)
  }

  @Test func corruptRegistryBlocksEditsUntilRepaired() throws {
    let folder = try folder(["registry.json": "{ broken"])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let file = LibraryRegistry.file(in: folder)
    let decisions = AppletDecisions(directory: folder)
    let existing = folder.appending(path: "first")
    let added = folder.appending(path: "added")
    let before = try Data(contentsOf: file.url)

    #expect(decisions.approval(of: added) == .off)
    #expect(decisions.readable == nil)
    #expect(!decisions.edit { $0.entries[added.path] = .init() })
    #expect(decisions.notice != nil)
    #expect(try Data(contentsOf: file.url) == before)

    let manifest = Data(#"{"name": "Probe"}"#.utf8)

    try file.write(LibraryRegistry(entries: [existing.path: .init(enabled: false, manifestHash: Library.Item.hash(manifest))]))
    #expect(decisions.edit { $0.entries[added.path] = .init(manifestHash: Library.Item.hash(manifest)) })
    #expect(decisions.notice == nil)
    #expect(try #require(try file.read()).approval(of: existing, manifest: manifest) == .off)
    #expect(try #require(try file.read()).approval(of: added, manifest: manifest) == .on)
  }

  @Test func aFailedStopIsEffectiveAndRetriedWithTheNextRegistrySave() throws {
    let folder = try folder(["Main.swift": main])
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
    }

    let file = LibraryRegistry.file(in: folder)
    let itemFolder = folder.appending(path: "first")
    let manifest = Data(#"{"name": "Probe"}"#.utf8)
    try file.write(.init(entries: [itemFolder.path: .init(manifestHash: Library.Item.hash(manifest))]))
    let decisions = AppletDecisions(directory: folder)

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(!decisions.edit(stopping: itemFolder.path) { _ in })
    #expect(decisions.approval(of: itemFolder) == .off)
    #expect(!decisions.mayServe(itemFolder))
    #expect(decisions.notice?.contains("has not been saved") == true)
    #expect(try #require(try file.read()).approval(of: itemFolder, manifest: manifest) == .on)

    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(decisions.edit { _ in })
    #expect(try #require(try file.read()).approval(of: itemFolder, manifest: manifest) == .off)
    #expect(decisions.notice == nil)
  }

  @Test func aCrashLastsUntilRestartOrRelaunchAndIsNeverSaved() throws {
    let text = #"{"name": "Probe"}"#
    let folder = try folder(["first/Main.swift": main, "first/\(Library.Item.appletManifest)": text])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let file = LibraryRegistry.file(in: folder)
    let itemFolder = Library.Item.canonicalFolder(folder.appending(path: "first", directoryHint: .isDirectory))
    let manifest = Data(text.utf8)
    try file.write(.init(entries: [LibraryRegistry.key(for: itemFolder): .init(manifestHash: Library.Item.hash(manifest), runHashes: try Library.Item.sourceHashes(in: itemFolder))]))
    let decisions = AppletDecisions(directory: folder)

    let key = LibraryRegistry.key(for: itemFolder)
    #expect(decisions.approval(of: itemFolder) == .on)

    decisions.recordCrash(at: key)
    #expect(decisions.approval(of: itemFolder) == .crashed)
    #expect(!decisions.mayServe(itemFolder))
    #expect(decisions.edit { _ in })
    #expect(try #require(try file.read()).approval(of: itemFolder, manifest: manifest) == .on)
    #expect(AppletDecisions(directory: folder).approval(of: itemFolder) == .on)

    decisions.clearCrash(at: key)
    #expect(decisions.approval(of: itemFolder) == .on)
  }

  @Test(arguments: [false, true])
  func aFolderWithoutAnAppletManifestIsNoApplet(hasManifest: Bool) throws {
    var files = ["README.md": "", "Main.swift": "struct Main {}"]
    if hasManifest { files["artifact.json"] = #"{"name":"Fixture"}"# }

    let folder = try folder(files)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(!Library.Item.isApplet(folder))
    if !hasManifest { #expect(throws: ToolFailure.self) { try Library.Item.adopt(folder, applet: false) } }
  }

  @Test func diagnosticsNameTheirFileAndLine() {
    let folder = URL(filePath: "/ext", directoryHint: .isDirectory)
    let files = [URL(filePath: "/ext/Main.swift"), URL(filePath: "/ext/Shared/Row.swift")]
    let entry = URL(filePath: "/cache/AppletEntry.swift")
    let output = """
      Main.swift:12:19: error: cannot convert value of type 'String' to specified type 'Int'
      let broken: Int = "x"
                        ^~~
      Shared/Row.swift:3:7: warning: variable 'count' was never mutated
      /cache/AppletEntry.swift:6:44: error: cannot find 'Main' in scope
      /cache/AppletEntry.swift:6:44: note: something else
      error: link command failed with exit code 1
      """

    #expect(AppletSources.diagnostics(in: output, folder: folder, files: files, entry: entry) == [
      CompilerDiagnostic(file: URL(filePath: "/ext/Main.swift"), line: 12, severity: .error, message: "cannot convert value of type 'String' to specified type 'Int'"),
      CompilerDiagnostic(file: URL(filePath: "/ext/Shared/Row.swift"), line: 3, severity: .warning, message: "variable 'count' was never mutated"),
      CompilerDiagnostic(severity: .error, message: "No file declares struct Main: Applet."),
      CompilerDiagnostic(severity: .error, message: "link command failed with exit code 1")
    ])
  }

  @Test func diagnosticsDropFilesThatWereNotCompiled() {
    let folder = URL(filePath: "/ext", directoryHint: .isDirectory)
    let output = """
      /Users/someone/.ssh/config:1:1: error: forged with sourceLocation
      ../Other/Main.swift:2:1: warning: outside the folder
      Shared/Missing.swift:3:1: note: not compiled
      Shared/../Main.swift:4:1: error: a compiled file by another path
      """

    #expect(AppletSources.diagnostics(in: output, folder: folder, files: [URL(filePath: "/ext/Main.swift")]) == [
      CompilerDiagnostic(severity: .error, message: "forged with sourceLocation"),
      CompilerDiagnostic(severity: .warning, message: "outside the folder"),
      CompilerDiagnostic(severity: .note, message: "not compiled"),
      CompilerDiagnostic(file: URL(filePath: "/ext/Main.swift"), line: 4, severity: .error, message: "a compiled file by another path")
    ])
  }

  @Test func theCompilerNamesSourcesRelativeToTheFolder() {
    let folder = URL(filePath: "/Users/someone/Code/board", directoryHint: .isDirectory)
    let toolchain = AppletSources.Toolchain(swiftc: URL(filePath: "/usr/bin/swiftc"), sdk: URL(filePath: "/sdk", directoryHint: .isDirectory))
    let arguments = AppletSources.compilerArguments(
      files: [folder.appending(path: "Main.swift"), folder.appending(path: "Shared/Row.swift")], entry: URL(filePath: "/cache/AppletEntry.swift"), output: URL(filePath: "/cache/1.dylib"), module: "Applet_1",
      sdk: AppletSDK(modules: URL(filePath: "/sdk"), frameworks: URL(filePath: "/fw")), toolchain: toolchain, profile: URL(filePath: "/cache/compile.sb"), sources: folder, cache: URL(filePath: "/modules"))

    #expect(Array(arguments.suffix(3)) == ["./Main.swift", "./Shared/Row.swift", "/cache/AppletEntry.swift"])
    #expect(arguments.filter { $0.contains("board") } == ["SOURCES=\(folder.path)"])
  }

  @Test func theEntryHandsOverMain() {
    #expect(AppletSources.entrySource.contains("AppletBox(Main.self)"))
  }

  @Test func appletBuildsAreKeptApartByFolder() {
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-ids-\(UUID().uuidString)", directoryHint: .isDirectory)
    let builds = AppletBuilds(sdk: AppletSDK(modules: URL(filePath: "/sdk"), frameworks: URL(filePath: "/fw")), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    let one = builds.build(for: URL(filePath: "/a/board"))
    let two = builds.build(for: URL(filePath: "/b/board"))

    #expect(one.id != two.id)
    #expect(one.id == Library.Item.id(for: URL(filePath: "/a/board")))
  }

  /// A stand-in for the kit the applet embeds: its module where the compiler looks for it, and its binary as a framework to link.
  private func standInKit(in root: URL) throws -> AppletSDK {
    let modules = root.appending(path: "SDK", directoryHint: .isDirectory)
    let frameworks = root.appending(path: "Frameworks", directoryHint: .isDirectory)
    let framework = frameworks.appending(path: "TheseusAppletKit.framework", directoryHint: .isDirectory)
    let source = root.appending(path: "Kit.swift")
    let kit = """
      @MainActor public protocol Applet { init() }

      public final class AppletBox {
        public init(_ type: any Applet.Type) {}
      }

      """

    for folder in [modules, framework] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    try Data(kit.utf8).write(to: source)

    let compiler = Process()
    compiler.executableURL = URL(filePath: "/usr/bin/xcrun")
    compiler.arguments = ["--sdk", "macosx", "swiftc", "-emit-library", "-parse-as-library", "-module-name", "TheseusAppletKit", "-emit-module", "-emit-module-path", modules.appending(path: "TheseusAppletKit.swiftmodule").path,
                          "-Xlinker", "-install_name", "-Xlinker", "@rpath/TheseusAppletKit.framework/TheseusAppletKit", "-o", framework.appending(path: "TheseusAppletKit").path, source.path]
    try compiler.run()
    compiler.waitUntilExit()
    #expect(compiler.terminationStatus == 0)

    return AppletSDK(modules: modules, frameworks: frameworks)
  }

  /// Waits for the build that a change to the folder starts.
  private func settled(_ build: AppletBuild, after earlier: AppletBuildResult?) async throws -> AppletBuildResult? {
    for _ in 0..<600 where build.isBuilding || build.result == earlier { try await Task.sleep(for: .milliseconds(100)) }

    return build.result
  }

  @Test func refusingTheSourceSnapshotStartsNoBuild() async throws {
    let folder = try folder(["Main.swift": main, "applet.json": #"{"name":"Board"}"#])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "RefusedBuild-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let builds = AppletBuilds(sdk: AppletSDK(modules: scratch, frameworks: scratch), directory: scratch, moduleCache: scratch)
    let build = builds.build(for: folder)
    let approved = try Library.Item.sourceHashes(in: folder)
    build.authorized = { $0 == approved }
    let observer = NSObject()
    build.observe(observer) {}
    defer { build.stopObserving(observer) }

    try Data("outside".utf8).write(to: folder.appending(path: "Main.swift"))
    await build.current()
    #expect(build.result == nil)
    #expect(build.sourceHashes == nil)
    #expect(!FileManager.default.fileExists(atPath: scratch.path))
  }

  @Test func aBuildCompilesAndThenReportsAnError() async throws {
    let folder = try folder(["Main.swift": main, "Shared/Where.swift": "public let here = #filePath\n"])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, scratch] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let builds = AppletBuilds(sdk: try standInKit(in: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    try Data(#"{"name":"Board"}"#.utf8).write(to: folder.appending(path: "applet.json"))
    let build = builds.build(for: folder)
    build.authorized = { _ in true }
    let observer = NSObject()
    var changes = 0

    build.observe(observer) { changes += 1 }
    defer { build.stopObserving(observer) }

    await build.current()

    guard case .built(let dylib, 1) = try await settled(build, after: nil) else { Issue.record("no first build: \(String(describing: build.result))"); return }

    let binary = try Data(contentsOf: dylib)
    #expect(binary.range(of: Data(folder.lastPathComponent.utf8)) == nil)
    #expect(binary.range(of: Data("Shared/Where.swift".utf8)) != nil)
    #expect(changes >= 2)

    let first = build.result
    try Data((main + "let broken: Int = \"x\"\n").utf8).write(to: folder.appending(path: "Main.swift"))

    await build.current()

    guard case .failed(let diagnostics, _) = try await settled(build, after: first) else { Issue.record("no failed build: \(String(describing: build.result))"); return }

    #expect(diagnostics.first?.file?.path == folder.appending(path: "Main.swift").standardizedFileURL.path)
    #expect(diagnostics.first?.line == 6)
    #expect(diagnostics.first?.severity == .error)
  }

  @Test func aSourceNamedLikeAnOptionIsRefused() async throws {
    let folder = try folder(["Main.swift": main, "-I.swift": ""])
    // The refusal comes before anything is written here.
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let builds = AppletBuilds(sdk: AppletSDK(modules: scratch, frameworks: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    try Data(#"{"name":"Board"}"#.utf8).write(to: folder.appending(path: "applet.json"))
    let build = builds.build(for: folder)
    build.authorized = { _ in true }
    let observer = NSObject()

    build.observe(observer) {}
    defer { build.stopObserving(observer) }

    await build.current()

    guard case .failed(let diagnostics, _) = try await settled(build, after: nil) else { Issue.record("no failed build: \(String(describing: build.result))"); return }

    #expect(diagnostics.map(\.file?.lastPathComponent) == ["-I.swift"])
  }

  @Test func aColdReopenChecksSourcesBeforeCallingTheOldBuildCurrent() async throws {
    let folder = try folder(["Main.swift": main])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, scratch] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let builds = AppletBuilds(sdk: try standInKit(in: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    try Data(#"{"name":"Board"}"#.utf8).write(to: folder.appending(path: "applet.json"))
    let build = builds.build(for: folder)
    build.authorized = { _ in true }
    let observer = NSObject()

    build.observe(observer) {}
    await build.current()
    let first = try await settled(build, after: nil)
    #expect(build.isCurrent)

    build.stopObserving(observer)
    try Data((main + "let broken: Int = \"x\"\n").utf8).write(to: folder.appending(path: "Main.swift"))
    build.observe(observer) {}
    defer { build.stopObserving(observer) }

    #expect(!build.isCurrent)
    #expect(build.result == first)

    await build.current()

    guard case .failed = try await settled(build, after: first) else { Issue.record("no rebuild: \(String(describing: build.result))"); return }

    #expect(build.isCurrent)
  }

  @Test func aHeldBuildWaitsUntilAskedOrReleased() async throws {
    let folder = try folder(["Main.swift": main])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, scratch] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let builds = AppletBuilds(sdk: try standInKit(in: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    try Data(#"{"name":"Board"}"#.utf8).write(to: folder.appending(path: "applet.json"))
    let build = builds.build(for: folder)
    build.authorized = { _ in true }
    let observer = NSObject()

    build.observe(observer) {}
    defer { build.stopObserving(observer) }

    await build.current()
    let first = try await settled(build, after: nil)

    build.isHeld = true
    try Data((main + "let broken: Int = \"x\"\n").utf8).write(to: folder.appending(path: "Main.swift"))
    await build.current()
    build.rebuild()

    #expect(!build.isBuilding)
    #expect(build.result == first)

    await build.current(evenIfHeld: true)

    guard case .failed = try await settled(build, after: first) else { Issue.record("no build while held: \(String(describing: build.result))"); return }

    let failed = build.result
    try Data(main.utf8).write(to: folder.appending(path: "Main.swift"))
    await build.current()
    #expect(build.result == failed)

    build.isHeld = false
    await build.current()

    guard case .built = try await settled(build, after: failed) else { Issue.record("no build after release: \(String(describing: build.result))"); return }
  }

  @Test func aBuildEndingAfterTheLastObserverLeftIsNotCurrent() async throws {
    let folder = try folder(["Main.swift": main])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "AppletBuildTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, scratch] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let builds = AppletBuilds(sdk: try standInKit(in: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory), moduleCache: scratch.appending(path: "Modules", directoryHint: .isDirectory))
    try Data(#"{"name":"Board"}"#.utf8).write(to: folder.appending(path: "applet.json"))
    let build = builds.build(for: folder)
    build.authorized = { _ in true }
    let observer = NSObject()

    build.observe(observer) {}
    build.rebuild()
    #expect(build.isBuilding)

    build.stopObserving(observer)
    for _ in 0..<600 where build.isBuilding { try await Task.sleep(for: .milliseconds(100)) }
    build.observe(observer) {}
    defer { build.stopObserving(observer) }

    #expect(!build.isBuilding)
    #expect(!build.isCurrent)
  }
}
