import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletControlTests {
  /// A batch's nil data removes a file and its nil expected value says the file was not there, so both must survive the message.
  @Test func aDataBatchKeepsItsRemovalsAndNewFiles() throws {
    let changes = [
      ControlDataChange(name: "items/a.json", data: Data("{}".utf8), expected: nil),
      ControlDataChange(name: "items/b.json", data: nil, expected: Data(#"{"id":"b"}"#.utf8))
    ]
    let call = try ControlCall(message: ControlCall.saveBatch(applet: "home", changes: changes).message())
    guard case .saveBatch(let applet, let decoded) = call else { Issue.record("saveBatch did not round-trip"); return }

    #expect(applet == "home")
    #expect(decoded.map(\.name) == ["items/a.json", "items/b.json"])
    #expect(decoded.map(\.data) == [Data("{}".utf8), nil])
    #expect(decoded.map(\.expected) == [nil, Data(#"{"id":"b"}"#.utf8)])
  }

  @Test func anEventCarriesItsFrameOrNone() throws {
    let frame = CGRect(x: 40, y: 80, width: 760, height: 480)

    for sent in [frame, nil] {
      let event = try ControlEvent(message: ControlEvent.showPanel(applet: "home", frame: sent).message())
      guard case .showPanel("home", let received) = event else { Issue.record("showPanel did not round-trip"); return }

      #expect(received == sent)
    }
  }

  @Test func aStatusKeepsHowTheBuildStands() throws {
    let status = ControlStatus(applet: "home", isConnected: true, isActive: true, frame: CGRect(x: 1, y: 2, width: 3, height: 4), build: .failed)
    guard case .status(let received) = try ControlEvent(message: ControlEvent.status(status).message()) else { Issue.record("status did not round-trip"); return }

    #expect(received == status)
  }

  @Test func compilerErrorsReadAsFileLineAndMessage() {
    let errors = [
      CompilerDiagnostic(file: URL(filePath: "/tmp/applet/Main.swift"), line: 12, severity: .error, message: "cannot find 'x' in scope"),
      CompilerDiagnostic(severity: .error, message: "No file declares struct Main: Applet.")
    ]

    #expect(errors.toolText == "/tmp/applet/Main.swift:12: cannot find 'x' in scope\nNo file declares struct Main: Applet.")
  }
}
