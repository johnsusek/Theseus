@testable import AppletHost
import Foundation
import Testing
import TheseusCore

@Suite struct WaitingEventsTests {
  private let start = ContinuousClock.now

  private func applets(_ events: [ControlEvent]) -> [String] {
    events.map { event in
      switch event {
      case .showPanel(let applet, _), .fixBuild(let applet, _), .approveTrigger(let applet, _), .imported(let applet, _): applet
      case .status(let status): status.applet
      }
    }
  }

  @Test func whatThePersonAskedForIsDroppedAfterAMinuteAndADroppedFileIsKept() {
    var waiting = WaitingEvents()

    waiting.add(.showPanel(applet: "old-panel", frame: nil), at: start)
    waiting.add(.imported(applet: "old-drop", paths: ["attachments/a.jpg"]), at: start)
    waiting.add(.fixBuild(applet: "new-fix", problem: "error"), at: start + .seconds(30))
    #expect(waiting.askers == ["old-panel", "new-fix"])

    #expect(applets(waiting.take(at: start + .seconds(61))) == ["old-drop", "new-fix"])
    #expect(waiting.take(at: start + .seconds(61)).isEmpty)
    #expect(waiting.askers.isEmpty)
  }

  @Test func theOldestEventsGoOncePastTheLimit() {
    var waiting = WaitingEvents()

    for index in 0..<(WaitingEvents.limit + 2) { waiting.add(.imported(applet: "\(index)", paths: []), at: start) }

    let kept = applets(waiting.take(at: start))

    #expect(kept.count == WaitingEvents.limit)
    #expect(kept.first == "2")
  }
}
