import Foundation
import Testing
@testable import TheseusCore

@MainActor
@Suite struct NativeArtifactTests {
  private func folder(_ files: [String: String]) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "NativeArtifactTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    for (path, text) in files {
      let file = folder.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
    }

    return folder
  }

  private let view = "import SwiftUI\n\nstruct ArtifactView: View {\n  var body: some View { Text(\"Hello\") }\n}\n"

  @Test func aFolderIsWebNativeOrBoth() throws {
    let web = try folder(["index.html": "<p>"])
    let native = try folder(["Main.swift": view])
    let both = try folder(["index.html": "<p>", "Shared/Row.swift": view])
    let neither = try folder(["notes.json": "{}", "node_modules/pkg/Thing.swift": view, ".hidden/Thing.swift": view])
    defer { for folder in [web, native, both, neither] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    #expect(LocalArtifact.content(of: web) == .web)
    #expect(LocalArtifact.content(of: native) == .native)
    #expect(LocalArtifact.content(of: both) == .both)
    #expect(LocalArtifact.content(of: neither) == nil)
    #expect(throws: ToolFailure.self) { try LocalArtifact.adopt(neither) }
    #expect(try LocalArtifact.adopt(native).manifest.name == native.lastPathComponent)
  }

  @Test func sourcesIncludeSubfoldersInPathOrder() throws {
    let folder = try folder(["Main.swift": view, "Shared/Row.swift": "", "Shared/Deep/Cell.swift": "", "build/Old.swift": "", "README.md": ""])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let root = folder.standardizedFileURL.path
    #expect(NativeArtifactSources.files(in: folder).map { String($0.path.dropFirst(root.count + 1)) } == ["Main.swift", "Shared/Deep/Cell.swift", "Shared/Row.swift"])
    #expect(NativeArtifactSources.files(in: folder, limit: 1).count == 1)
  }

  @Test func theStampChangesWithAFile() throws {
    let folder = try folder(["Main.swift": view])
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let before = NativeArtifactSources.stamp(of: NativeArtifactSources.files(in: folder))
    try Data((view + "// more\n").utf8).write(to: folder.appending(path: "Main.swift"))

    #expect(NativeArtifactSources.stamp(of: NativeArtifactSources.files(in: folder)) != before)
  }

  @Test func diagnosticsNameTheirFileAndLine() {
    let entry = URL(filePath: "/cache/ArtifactEntry.swift")
    let output = """
      /art/Main.swift:12:19: error: cannot convert value of type 'String' to specified type 'Int'
      let broken: Int = "x"
                        ^~~
      /art/Shared/Row.swift:3:7: warning: variable 'count' was never mutated
      /cache/ArtifactEntry.swift:6:44: error: cannot find 'ArtifactView' in scope
      /cache/ArtifactEntry.swift:6:44: note: something else
      error: link command failed with exit code 1
      """

    #expect(NativeArtifactSources.diagnostics(in: output, entry: entry) == [
      CompilerDiagnostic(file: URL(filePath: "/art/Main.swift"), line: 12, severity: .error, message: "cannot convert value of type 'String' to specified type 'Int'"),
      CompilerDiagnostic(file: URL(filePath: "/art/Shared/Row.swift"), line: 3, severity: .warning, message: "variable 'count' was never mutated"),
      CompilerDiagnostic(severity: .error, message: "No file declares struct ArtifactView: View."),
      CompilerDiagnostic(severity: .error, message: "link command failed with exit code 1")
    ])
  }

  /// Waits for the build that a change to the folder starts.
  private func settled(_ build: NativeArtifactBuild, after earlier: NativeBuildResult?) async throws -> NativeBuildResult? {
    for _ in 0..<600 where build.isBuilding || build.result == earlier { try await Task.sleep(for: .milliseconds(100)) }

    return build.result
  }

  @Test func aBuildCompilesAndThenReportsAnError() async throws {
    let folder = try folder(["Main.swift": view])
    let cache = FileManager.default.temporaryDirectory.appending(path: "NativeArtifactTests-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { for folder in [folder, cache] { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } } }

    let build = NativeArtifactBuilds(directory: cache).build(for: try LocalArtifact.adopt(folder))
    let observer = NSObject()
    var changes = 0

    build.observe(observer) { changes += 1 }
    defer { build.stopObserving(observer) }

    guard case .built(let dylib, 1) = try await settled(build, after: nil) else { Issue.record("no first build: \(String(describing: build.result))"); return }

    #expect(FileManager.default.fileExists(atPath: dylib.path))
    #expect(changes >= 2)

    let first = build.result
    try Data((view + "let broken: Int = \"x\"\n").utf8).write(to: folder.appending(path: "Main.swift"))

    guard case .failed(let diagnostics, _) = try await settled(build, after: first) else { Issue.record("no failed build: \(String(describing: build.result))"); return }

    #expect(diagnostics.first?.file?.lastPathComponent == "Main.swift")
    #expect(diagnostics.first?.line == 6)
    #expect(diagnostics.first?.severity == .error)
  }
}
