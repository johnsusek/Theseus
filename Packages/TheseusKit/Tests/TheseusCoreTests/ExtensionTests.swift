import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct ExtensionTests {
  private func folder(_ files: [String: String]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ExtensionTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    for (path, text) in files {
      let file = folder.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    return folder
  }

  private let main = "import TheseusExtensionKit\n\nstruct Main: TheseusExtension {\n  init() {}\n}\n"

  @Test func sourcesIncludeSubfoldersInPathOrderButNotData() throws {
    let folder = try folder(["Main.swift": main, "Shared/Row.swift": "", "Shared/Deep/Cell.swift": "", "data/Old.swift": "", "build/Old.swift": "", "README.md": ""])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let root = folder.standardizedFileURL.path
    #expect(ExtensionSources.files(in: folder).map { String($0.path.dropFirst(root.count + 1)) } == ["Main.swift", "Shared/Deep/Cell.swift", "Shared/Row.swift"])
  }

  @Test func theStampChangesWithAFile() throws {
    let folder = try folder(["Main.swift": main])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let before = ExtensionSources.stamp(of: ExtensionSources.files(in: folder))
    try Data((main + "// more\n").utf8).write(to: folder.appending(path: "Main.swift"))

    #expect(ExtensionSources.stamp(of: ExtensionSources.files(in: folder)) != before)
  }

  @Test func moduleNamesAreIdentifiers() {
    #expect(ExtensionSources.moduleName(id: "serving-scaler", generation: 3) == "Ext_serving_scaler_3")
    #expect(ExtensionSources.moduleName(id: "Café 2", generation: 12) == "Ext_Caf__2_12")
  }

  @Test func addressesNameTheExtensionAndItsTab() throws {
    let address = ExtensionAddress(id: "serving scaler", tab: "Scaler Tab")

    #expect(address.url.absoluteString == "extension://serving%20scaler/Scaler%20Tab")
    #expect(ExtensionAddress(address.url.absoluteString) == address)
    #expect(ExtensionAddress("artifact://abc/") == nil)
    #expect(ViewerItems.pageId(address.url) == "page:extension://serving%20scaler/Scaler%20Tab")
    #expect(ViewerItems.pageId(ExtensionAddress(id: "serving scaler", tab: "Other").url) != ViewerItems.pageId(address.url))
  }

  @Test func aFolderWithoutAPageOrSwiftIsNoArtifact() throws {
    let folder = try folder(["README.md": "", "data/Old.swift": ""])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    #expect(throws: ToolFailure.self) { try LocalArtifact.adopt(folder) }
  }

  @Test func diagnosticsNameTheirFileAndLine() {
    let entry = URL(filePath: "/cache/ExtensionEntry.swift")
    let output = """
      /ext/Main.swift:12:19: error: cannot convert value of type 'String' to specified type 'Int'
      let broken: Int = "x"
                        ^~~
      /ext/Shared/Row.swift:3:7: warning: variable 'count' was never mutated
      /cache/ExtensionEntry.swift:6:44: error: cannot find 'Main' in scope
      /cache/ExtensionEntry.swift:6:44: note: something else
      error: link command failed with exit code 1
      """

    #expect(ExtensionSources.diagnostics(in: output, entry: entry) == [
      CompilerDiagnostic(file: URL(filePath: "/ext/Main.swift"), line: 12, severity: .error, message: "cannot convert value of type 'String' to specified type 'Int'"),
      CompilerDiagnostic(file: URL(filePath: "/ext/Shared/Row.swift"), line: 3, severity: .warning, message: "variable 'count' was never mutated"),
      CompilerDiagnostic(severity: .error, message: "No file declares struct Main: TheseusExtension."),
      CompilerDiagnostic(severity: .error, message: "link command failed with exit code 1")
    ])
  }

  @Test func anArtifactEntryWrapsMainInOneTab() {
    let entry = URL(filePath: "/cache/ExtensionEntry.swift")
    let source = ExtensionSources.entrySource(.artifact)

    #expect(source.contains("ViewerTab(\"\", systemImage: \"\", id: \"main\") { Main() }"))
    #expect(source.contains("ExtensionBox(ArtifactMain.self)"))
    #expect(ExtensionSources.entrySource(.extension).contains("ExtensionBox(Main.self)"))
    #expect(ExtensionSources.diagnostics(in: "/cache/ExtensionEntry.swift:8:5: error: cannot find 'Main' in scope", entry: entry, kind: .artifact) == [
      CompilerDiagnostic(severity: .error, message: "No file declares struct Main: Artifact.")
    ])
  }

  @Test func artifactBuildsAreKeptApartByFolder() {
    let builds = ExtensionBuilds(sdk: ExtensionSDK(modules: URL(filePath: "/sdk"), frameworks: URL(filePath: "/fw")), directory: FileManager.default.temporaryDirectory.appending(path: "ExtensionTests-ids-\(UUID().uuidString)"))
    let one = builds.build(for: URL(filePath: "/a/board"), kind: .artifact)
    let two = builds.build(for: URL(filePath: "/b/board"), kind: .artifact)

    #expect(one.id != two.id)
    #expect(one.id == "artifact-" + LocalArtifact.id(for: URL(filePath: "/a/board")))
    #expect(builds.build(for: URL(filePath: "/c/board")).id == "board")
  }

  /// A stand-in for the kit the app embeds: its module where the compiler looks for it, and its binary as a framework to link.
  private func standInKit(in root: URL) throws -> ExtensionSDK {
    let modules = root.appending(path: "SDK", directoryHint: .isDirectory)
    let frameworks = root.appending(path: "Frameworks", directoryHint: .isDirectory)
    let framework = frameworks.appending(path: "TheseusExtensionKit.framework", directoryHint: .isDirectory)
    let source = root.appending(path: "Kit.swift")
    let kit = """
      @MainActor public protocol TheseusExtension { init() }

      public final class ExtensionBox {
        public init(_ type: any TheseusExtension.Type) {}
      }

      """

    for folder in [modules, framework] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    try Data(kit.utf8).write(to: source)

    let compiler = Process()
    compiler.executableURL = URL(filePath: "/usr/bin/xcrun")
    compiler.arguments = ["--sdk", "macosx", "swiftc", "-emit-library", "-parse-as-library", "-module-name", "TheseusExtensionKit", "-emit-module", "-emit-module-path", modules.appending(path: "TheseusExtensionKit.swiftmodule").path,
                          "-Xlinker", "-install_name", "-Xlinker", "@rpath/TheseusExtensionKit.framework/TheseusExtensionKit", "-o", framework.appending(path: "TheseusExtensionKit").path, source.path]
    try compiler.run()
    compiler.waitUntilExit()
    #expect(compiler.terminationStatus == 0)

    return ExtensionSDK(modules: modules, frameworks: frameworks)
  }

  /// Waits for the build that a change to the folder starts.
  private func settled(_ build: ExtensionBuild, after earlier: ExtensionBuildResult?) async throws -> ExtensionBuildResult? {
    for _ in 0..<600 where build.isBuilding || build.result == earlier { try await Task.sleep(for: .milliseconds(100)) }

    return build.result
  }

  @Test func aBuildCompilesAndThenReportsAnError() async throws {
    let folder = try folder(["Main.swift": main])
    let scratch = FileManager.default.temporaryDirectory.appending(path: "ExtensionTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, scratch] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let builds = ExtensionBuilds(sdk: try standInKit(in: scratch), directory: scratch.appending(path: "Builds", directoryHint: .isDirectory))
    let build = builds.build(for: folder)
    let observer = NSObject()
    var changes = 0

    build.observe(observer) { changes += 1 }
    defer { build.stopObserving(observer) }

    await build.current()

    guard case .built(let dylib, 1) = try await settled(build, after: nil) else { Issue.record("no first build: \(String(describing: build.result))"); return }

    #expect(FileManager.default.fileExists(atPath: dylib.path))
    #expect(changes >= 2)

    let first = build.result
    try Data((main + "let broken: Int = \"x\"\n").utf8).write(to: folder.appending(path: "Main.swift"))

    guard case .failed(let diagnostics, _) = try await settled(build, after: first) else { Issue.record("no failed build: \(String(describing: build.result))"); return }

    #expect(diagnostics.first?.file?.lastPathComponent == "Main.swift")
    #expect(diagnostics.first?.line == 6)
    #expect(diagnostics.first?.severity == .error)
  }
}
