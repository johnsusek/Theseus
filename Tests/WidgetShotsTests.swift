import AppKit
import StatsSnapshot
import SwiftUI
import Testing
import TheseusCore
import WidgetViews

/// Renders each widget at each size it supports, light and dark, from the sample snapshot into `build/widget-shots`, with a
/// numbered contact sheet. The system's own vibrant and accented looks only show on a real desktop. It runs only when asked:
/// `TEST_RUNNER_WIDGET_SHOTS=1 xcodebuild test ... -only-testing:TheseusTests/WidgetShotsTests`.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["WIDGET_SHOTS"] != nil)) struct WidgetShotsTests {
  @Test func renderWidgets() throws {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/widget-shots")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let weekly = try #require(StatsSnapshot.sample.weekly)
    let fable = try #require(StatsSnapshot.sample.fable)
    let session = try #require(StatsSnapshot.sample.session)
    let contexts = StatsSnapshot.sample.largeContexts
    // The week at 96%, running out 7 hours on, where the percent used and the run-out time would share a spot.
    var nearlyFull = weekly
    let last = nearlyFull.windows.count - 1
    nearlyFull.windows[last].points = nearlyFull.windows[last].points.map { BurnCurve.Point(hours: $0.hours, percent: $0.percent * 96 / weekly.percent) }
    nearlyFull.projection = [BurnCurve.Point(hours: 53, percent: 96), BurnCurve.Point(hours: 60, percent: 100)]
    nearlyFull.runsOut = nearlyFull.windows[last].start.addingTimeInterval(60 * 3600)
    nearlyFull.band = []
    let faces: [(name: String, view: AnyView, size: CGSize)] = [
      ("weekly-small", AnyView(BurnView(curve: weekly, title: WidgetStrings.weeklyShort, isMedium: false)), CGSize(width: 164, height: 164)),
      ("weekly-medium", AnyView(BurnView(curve: weekly, title: WidgetStrings.weeklyTitle, isMedium: true)), CGSize(width: 344, height: 164)),
      ("weekly-nearly-full-medium", AnyView(BurnView(curve: nearlyFull, title: WidgetStrings.weeklyTitle, isMedium: true)), CGSize(width: 344, height: 164)),
      ("weekly-credits-small", AnyView(BurnView(curve: .creditsSample, title: WidgetStrings.weeklyShort, isMedium: false)), CGSize(width: 164, height: 164)),
      ("weekly-credits-medium", AnyView(BurnView(curve: .creditsSample, title: WidgetStrings.weeklyTitle, isMedium: true)), CGSize(width: 344, height: 164)),
      ("fable-medium", AnyView(BurnView(curve: fable, title: WidgetStrings.fableTitle, isMedium: true)), CGSize(width: 344, height: 164)),
      ("session-small", AnyView(BurnView(curve: session, title: WidgetStrings.sessionShort, isMedium: false)), CGSize(width: 164, height: 164)),
      ("session-medium", AnyView(BurnView(curve: session, title: WidgetStrings.sessionTitle, isMedium: true)), CGSize(width: 344, height: 164)),
      ("contexts-medium", AnyView(LargeContextsView(contexts: contexts, rows: 3)), CGSize(width: 344, height: 164)),
      ("contexts-large", AnyView(LargeContextsView(contexts: contexts, rows: 7)), CGSize(width: 344, height: 344)),
      ("contexts-empty", AnyView(LargeContextsView(contexts: [], rows: 3)), CGSize(width: 344, height: 164))
    ]
    var names: [(file: String, width: CGFloat)] = []

    for face in faces {
      for scheme in [ColorScheme.light, .dark] {
        let view = face.view
          .padding(16)
          .frame(width: face.size.width, height: face.size.height, alignment: .topLeading)
          .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.93))
          .clipShape(RoundedRectangle(cornerRadius: 22))
          .environment(\.colorScheme, scheme)
          .tint(.accentColor)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let name = "\(face.name)-\(scheme == .dark ? "dark" : "light").png"
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: name))
        names.append((name, face.size.width))
      }
    }

    let cells = names.enumerated().map { index, name in "<figure><img src=\"\(name.file)\" width=\"\(Int(name.width))\"><figcaption>\(index + 1). \(name.file)</figcaption></figure>" }.joined()
    let page = "<!doctype html><meta charset=\"utf-8\"><title>Widget Shots</title><style>body{font:13px -apple-system;background:#888;display:flex;flex-wrap:wrap;gap:24px;padding:24px}figure{margin:0}</style>\(cells)"
    try page.write(to: folder.appending(path: "index.html"), atomically: true, encoding: .utf8)
  }
}
