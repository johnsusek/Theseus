import Testing
@testable import AppletHost

/// A Dock applet adds to its panel's prompt only while the person is using it: it is the frontmost app and saw a click or key within
/// the last second.
struct DockRequestsTests {
  @Test func onlyTheFrontmostAppletRightAfterInputMayInsert() {
    #expect(DockHost.mayInsert(applet: "pantry", frontmost: "net.johnsolo.Theseus.applet.pantry", secondsSinceInput: 0.2))
    #expect(DockHost.mayInsert(applet: "pantry", frontmost: "net.johnsolo.Theseus.applet.pantry", secondsSinceInput: 1))
    #expect(!DockHost.mayInsert(applet: "pantry", frontmost: "net.johnsolo.Theseus.applet.pantry", secondsSinceInput: 1.5))
    #expect(!DockHost.mayInsert(applet: "pantry", frontmost: "net.johnsolo.Theseus.applet.notes", secondsSinceInput: 0.2))
    #expect(!DockHost.mayInsert(applet: "pantry", frontmost: "net.johnsolo.Theseus.agent", secondsSinceInput: 0.2))
    #expect(!DockHost.mayInsert(applet: "pantry", frontmost: nil, secondsSinceInput: 0.2))
  }
}
