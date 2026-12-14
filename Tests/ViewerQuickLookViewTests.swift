import AppKit
import Quartz
import Testing
@testable import TheseusUI

@MainActor
struct ViewerQuickLookViewTests {
  @Test func switchesFilesAndRecreatesPreviewsAfterWindowChanges() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerQuickLook-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Issue.record(error)
      }
    }

    let firstFile = folder.appending(path: "first.txt")
    let secondFile = folder.appending(path: "second.txt")
    try Data("First preview".utf8).write(to: firstFile)
    try Data("Second preview".utf8).write(to: secondFile)

    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    let firstWindow = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    let secondWindow = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    firstWindow.isReleasedWhenClosed = false
    secondWindow.isReleasedWhenClosed = false
    let host = NSView(frame: frame)
    let view = ViewerQuickLookView(frame: frame)
    host.addSubview(view)
    defer {
      view.clear()
      firstWindow.close()
      secondWindow.close()
    }

    view.show(firstFile)
    #expect(view.subviews.isEmpty)
    firstWindow.contentView?.addSubview(host)
    let firstPreview = try #require(view.subviews.first as? QLPreviewView)
    #expect(firstPreview.previewItem?.previewItemURL == firstFile)
    #expect(!firstPreview.shouldCloseWithWindow)

    view.show(firstFile)
    #expect(view.subviews.first === firstPreview)

    view.show(secondFile)
    let secondPreview = try #require(view.subviews.first as? QLPreviewView)
    #expect(secondPreview !== firstPreview)
    #expect(secondPreview.previewItem?.previewItemURL == secondFile)
    #expect(firstPreview.previewItem == nil)

    host.removeFromSuperview()
    #expect(view.subviews.isEmpty)
    #expect(secondPreview.previewItem == nil)

    secondWindow.contentView?.addSubview(host)
    let remountedPreview = try #require(view.subviews.first as? QLPreviewView)
    #expect(remountedPreview !== secondPreview)
    #expect(remountedPreview.previewItem?.previewItemURL == secondFile)

    view.clear()
    #expect(view.subviews.isEmpty)
    #expect(remountedPreview.previewItem == nil)
  }
}
