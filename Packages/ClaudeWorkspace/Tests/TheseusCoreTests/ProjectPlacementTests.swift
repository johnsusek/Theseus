import Foundation
import Testing
import TheseusCore

struct ProjectPlacementTests {
  let app = "/tmp/app"
  let lib = "/tmp/lib"
  let docs = "/tmp/docs"
  let scratch = "/tmp/Scratch"

  @Test func aWindowShowingTheProjectComesForwardFirst() {
    let windows = [PlacedWindow(projects: [lib, app], shown: lib, collects: true), PlacedWindow(projects: [app], shown: app, collects: false)]

    #expect(placement(of: app, in: windows) == .select(1))
  }

  @Test func elseAWindowHoldingTheProjectShowsIt() {
    let windows = [PlacedWindow(projects: [docs], shown: docs, collects: false), PlacedWindow(projects: [lib, app], shown: lib, collects: true)]

    #expect(placement(of: app, in: windows) == .select(1))
  }

  @Test func elseTheMainWindowTakesItWhenItCollects() {
    let windows = [PlacedWindow(projects: [lib], shown: lib, collects: true), PlacedWindow(projects: [docs], shown: docs, collects: false)]

    #expect(placement(of: app, in: windows) == .add(0))
  }

  @Test func elseANewWindowOpens() {
    let windows = [PlacedWindow(projects: [lib], shown: lib, collects: false), PlacedWindow(projects: [docs], shown: docs, collects: true)]

    #expect(placement(of: app, in: windows) == .newWindow)
    #expect(placement(of: app, in: []) == .newWindow)
  }

  @Test func loneScratchWindowsTakeNoPart() {
    let windows = [PlacedWindow(projects: [scratch], shown: scratch, collects: false, isLoneScratch: true), PlacedWindow(projects: [lib], shown: lib, collects: true)]

    #expect(placement(of: scratch, in: windows) == .newWindow)
    #expect(placement(of: app, in: windows) == .newWindow)
  }

  @Test func aPreferredWindowHoldingTheProjectWins() {
    let windows = [PlacedWindow(projects: [app], shown: app, collects: false), PlacedWindow(projects: [lib, app], shown: lib, collects: true)]

    #expect(placement(of: app, in: windows, preferred: 1) == .select(1))
    #expect(placement(of: docs, in: windows, preferred: 1) == .newWindow)
  }

  /// A window holding two projects collects even with its column hidden; the window that computes `collects` decides that.
  @Test func aMainWindowCollectingOnlyByItsProjectsTakesMore() {
    let windows = [PlacedWindow(projects: [lib, docs], shown: lib, collects: true)]

    #expect(placement(of: app, in: windows) == .add(0))
  }

  @Test func savedWindowsKeepEveryProject() throws {
    let saved = SavedWindow(projects: [.init(path: lib, session: "one"), .init(path: app, session: nil)], shown: app, collapsed: [lib], messageAge: 4, changedFilesOnly: true, frame: CGRect(x: 1, y: 2, width: 3, height: 4))
    let decoded = try JSONDecoder().decode(SavedWindow.self, from: JSONEncoder().encode(saved))

    #expect(decoded == saved)
  }
}
