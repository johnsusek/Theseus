import Foundation
import SwiftUI
import Testing
@testable import TheseusApp
import TheseusCore
@_spi(Host) import TheseusExtensionKit

private struct Main: Artifact {
  var body: some Contribution {
    AppWindow { Text("Inventory") }
    AppWindow("Floor Plan", id: "floor-plan") { Text("Plan") }
    AppWindow("Rooms") { Text("Rooms") }
    ViewerTab(systemImage: "house") { Text("Tab") }
  }
}

@MainActor
@Suite struct AppWindowTests {
  @Test func windowsKeepTheirOrderAndTakeTheirTitleAsId() {
    let windows = Main().contributions.compactMap { $0 as? AppWindow }

    #expect(windows.map(\.mount.id) == ["", "floor-plan", "Rooms"])
    #expect(windows.map(\.mount.title) == ["", "Floor Plan", "Rooms"])
  }

  @Test func contentsAcceptAnUntitledFirstWindowOnly() {
    let item = { (id: String) in Mount(id: id, title: id, systemImage: "") }
    let valid = RunnerContents(tabs: [], lists: [], windows: [item(""), item("floor-plan")], image: nil)
    let untitledSecond = RunnerContents(tabs: [], lists: [], windows: [item("main"), item("")], image: nil)
    let repeated = RunnerContents(tabs: [], lists: [], windows: [item("a"), item("a")], image: nil)

    #expect(valid.isValid)
    #expect(!untitledSecond.isValid)
    #expect(!repeated.isValid)
  }

  @Test func windowScenesRoundTripTheirIds() throws {
    let scene = RunnerScene(artifact: "0a1b2c3d4e5f6a7b", surface: .window, item: "floor-plan", window: "app", page: "")

    #expect(try #require(RunnerScene(id: scene.id)) == scene)
  }
}
