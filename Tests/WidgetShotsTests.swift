import AppKit
import StatsSnapshot
import SwiftUI
import Testing
import TheseusCore
import WidgetViews

/// Renders each burn widget at each size it supports, light and dark, from the sample snapshot into `build/widget-shots`, with a
/// numbered contact sheet. The system's own vibrant and accented looks only show on a real desktop.
@MainActor @Suite struct WidgetShotsTests {
  @Test func renderBurn() throws {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/widget-shots")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let weekly = try #require(StatsSnapshot.sample.weekly)
    let fable = try #require(StatsSnapshot.sample.fable)
    let faces: [(name: String, curve: BurnCurve, title: LocalizedStringResource, isMedium: Bool)] = [
      ("weekly-small", weekly, WidgetStrings.weeklyShort, false),
      ("weekly-medium", weekly, WidgetStrings.weeklyTitle, true),
      ("fable-medium", fable, WidgetStrings.fableTitle, true)
    ]
    var names: [String] = []

    for face in faces {
      for scheme in [ColorScheme.light, .dark] {
        let view = BurnView(curve: face.curve, title: face.title, isMedium: face.isMedium, now: .now)
          .padding(16)
          .frame(width: face.isMedium ? 344 : 164, height: 164, alignment: .topLeading)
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
        names.append(name)
      }
    }

    let cells = names.enumerated().map { index, name in "<figure><img src=\"\(name)\" height=\"164\"><figcaption>\(index + 1). \(name)</figcaption></figure>" }.joined()
    let page = "<!doctype html><meta charset=\"utf-8\"><title>Widget Shots</title><style>body{font:13px -apple-system;background:#888;display:flex;flex-wrap:wrap;gap:24px;padding:24px}figure{margin:0}</style>\(cells)"
    try page.write(to: folder.appending(path: "index.html"), atomically: true, encoding: .utf8)
  }
}
