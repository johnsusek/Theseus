import AppKit
import Testing
import TheseusCore
import UniformTypeIdentifiers
@_spi(Host) import TheseusAppletKit

@MainActor
@Suite struct FileDropTests {
  private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)

  private func area(_ frame: NSRect, _ types: [UTType] = []) -> FileDropView {
    let view = FileDropView()

    view.types = types
    view.frame = frame
    window.contentView?.addSubview(view)
    return view
  }

  @Test func theInnermostViewThatTakesTheTypeIsTargeted() {
    let outer = area(NSRect(x: 0, y: 0, width: 200, height: 200))
    let inner = area(NSRect(x: 50, y: 50, width: 50, height: 50), [.image])
    var targeted: [String] = []

    outer.onTarget = { targeted.append("outer \($0)") }
    inner.onTarget = { targeted.append("inner \($0)") }

    #expect(FileDropView.target(NSPoint(x: 10, y: 10), in: window, dragged: [.pdf]) == [])
    #expect(FileDropView.target(NSPoint(x: 60, y: 60), in: window, dragged: [.png]) == [.image])
    #expect(FileDropView.target(NSPoint(x: 60, y: 60), in: window, dragged: [.pdf]) == nil)
    #expect(targeted == ["outer true", "outer false", "inner true", "inner false"] || targeted == ["outer true", "inner true", "outer false", "inner false"])
  }

  @Test func aDropReachesTheViewUnderItWithItsBytes() {
    let view = area(NSRect(x: 0, y: 0, width: 50, height: 50))
    var names: [String] = []

    view.perform = { names = $0.map(\.name) }

    let file = PickedFile(name: "notes.txt", type: .plainText, data: Data("hi".utf8))
    #expect(!FileDropView.drop([file], at: NSPoint(x: 100, y: 100), in: window))
    #expect(FileDropView.drop([file], at: NSPoint(x: 10, y: 10), in: window))
    #expect(names == ["notes.txt"])

    view.types = [.image]
    #expect(!FileDropView.drop([file], at: NSPoint(x: 10, y: 10), in: window))
    #expect(FileDropView.drop([file, PickedFile(name: "a.png", type: .png, data: Data())], at: NSPoint(x: 10, y: 10), in: window))
    #expect(names == ["a.png"])

    view.isEnabled = false
    #expect(!FileDropView.drop([file], at: NSPoint(x: 10, y: 10), in: window))
  }
}
