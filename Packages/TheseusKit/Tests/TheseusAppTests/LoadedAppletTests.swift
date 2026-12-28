import Foundation
import Testing
import TheseusCore
@testable import TheseusApp

@MainActor
struct LoadedAppletTests {
  @Test func aFailedBuildBlocksToolsEvenWithThePreviousSceneLoaded() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let builds = AppletBuilds(sdk: AppletSDK(modules: root, frameworks: root), directory: root.appending(path: "builds"), moduleCache: root)
    let loaded = LoadedApplet(build: builds.build(for: root), name: "Notes")
    loaded.loaded(RunnerContents(tabs: []), generation: 1, name: "Notes")
    loaded.print("previous build")
    let errors = [CompilerDiagnostic(severity: .error, message: "Missing argument")]
    var actions = 0

    do {
      try await loaded.withBuildResult(errors, forClaude: true) { _ in actions += 1 }
      Issue.record("The tool did not stop on compiler errors.")
    } catch {
      #expect(error.localizedDescription.contains("Missing argument"))
      #expect(!error.localizedDescription.contains("previous build"))
    }

    #expect(actions == 0)
    let displayed = try await loaded.withBuildResult(errors, forClaude: false) { $0 }
    #expect(displayed == errors)
    loaded.runnerExited()
    #expect(loaded.contents == nil)
    #expect(loaded.console.isEmpty)
    #expect(loaded.generation == 0)
  }
}
