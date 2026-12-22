import Foundation
import SwiftUI
import Testing
@testable import TheseusApp
import TheseusCore
@_spi(Host) import TheseusAppletKit

private struct Main: Applet {
  var body: some Contribution {
    AppletWindow { Text("Inventory") }
    AppletWindow("Floor Plan", id: "floor-plan") { Text("Plan") }
    AppletWindow("Rooms") { Text("Rooms") }
    ViewerTab(systemImage: "house") { Text("Tab") }
  }
}

@MainActor
@Suite struct AppletWindowTests {
  @Test func windowsKeepTheirOrderAndTakeTheirTitleAsId() {
    let windows = Main().contributions.compactMap { $0 as? AppletWindow }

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
    let scene = RunnerScene(applet: "0a1b2c3d4e5f6a7b", surface: .window, item: "floor-plan", window: "applet", page: "")

    #expect(try #require(RunnerScene(id: scene.id)) == scene)
  }
}
