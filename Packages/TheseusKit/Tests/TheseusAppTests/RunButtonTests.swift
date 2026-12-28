import AppKit
import Foundation
import Testing
@testable import TheseusApp
import TheseusCore

@MainActor
struct RunButtonTests {
  /// A list of one entry whose cell ends in its run button, as in the Run list.
  final class RunList: SidebarListController<WindowServers.Entry> {
    let entry = WindowServers.Entry(id: .task("build"), run: nil, configured: true, configuredAddress: nil, configuredCommand: ["make"])
    let runButton = RunButton()

    init(bookmarks: BookmarkStore) {
      super.init(label: "Run", empty: "", opensOn: [.doubleClick], bookmarks: bookmarks, id: \.id)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RunList is built in code") }

    override func sections() -> [Section] { [Section(rows: [entry])] }

    override func cell(for row: WindowServers.Entry, shown: NSView?) -> NSView? {
      let cell = shown as? SidebarRowCell ?? outline.rowCell(NSUserInterfaceItemIdentifier("RunCell")) { runButton }
      runButton.show(row, in: cell)
      return cell
    }
  }

  @Test func theHoveredRowsButtonTakesItsClicks() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "RunButtonTests-\(UUID().uuidString)")
    let list = RunList(bookmarks: BookmarkStore(directory: folder))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = list.view
    list.relist()
    window.layoutIfNeeded()

    var clicks = 0
    list.runButton.onClick = { clicks += 1 }
    let button = try #require(list.runButton.subviews.compactMap { $0 as? NSButton }.first)
    #expect(button.isHidden)

    let center = list.runButton.convert(NSPoint(x: list.runButton.bounds.midX, y: list.runButton.bounds.midY), to: nil)
    let moved = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: center, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))

    list.runButton.mouseEntered(with: moved)
    #expect(!button.isHidden)
    #expect(window.contentView?.superview?.hitTest(center) === button)

    button.performClick(nil)
    #expect(clicks == 1)

    list.runButton.mouseExited(with: moved)
    #expect(button.isHidden)
  }
}
