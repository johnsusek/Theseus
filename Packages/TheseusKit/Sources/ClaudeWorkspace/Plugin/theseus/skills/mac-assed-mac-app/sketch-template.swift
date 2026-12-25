import SwiftUI

struct ContentView: View {
  var body: some View {
    Text("Sketch").frame(minWidth: 400, minHeight: 300)
  }
}

// An unbundled binary needs a regular activation policy to get a Dock icon and menu bar.
// Every launch sets the window to 1200x768, pinned to the right edge of the screen and vertically centered.
// On reload (SKETCH_RELOAD=1) the window comes forward without taking keyboard focus.
// The window number goes to SKETCH_WINDOW_FILE for screencapture.
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    let environment = ProcessInfo.processInfo.environment
    let reload = environment["SKETCH_RELOAD"] == "1"

    if !reload { NSApp.activate() }

    DispatchQueue.main.async {
      let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
      let size = NSSize(width: 1200, height: 768)

      for window in NSApp.windows {
        window.setFrame(NSRect(x: visible.maxX - size.width, y: visible.midY - size.height / 2, width: size.width, height: size.height), display: true)

        if reload { window.orderFrontRegardless() }
      }

      guard let path = environment["SKETCH_WINDOW_FILE"], let window = NSApp.windows.first else { return }

      do {
        try String(window.windowNumber).write(toFile: path, atomically: true, encoding: .utf8)
      } catch {
        print("Couldn't write window number: \(error)")
      }
    }
  }
}

@main
struct SketchApp: App {
  @NSApplicationDelegateAdaptor var delegate: AppDelegate

  var body: some Scene {
    WindowGroup("Sketch") { ContentView() }
  }
}
