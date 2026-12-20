import AppKit
import ScreenCaptureKit

/// A window's picture, toolbar and sidebar included, which ScreenCaptureKit takes of the process's own windows with no prompt.
@MainActor
enum ShellPicture {
  static func take(of window: NSWindow) async throws -> RunnerAnswer {
    let content = try await SCShareableContent.currentProcess
    guard let match = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
      throw RunnerFailure(description: "The window is not on screen.")
    }

    let filter = SCContentFilter(desktopIndependentWindow: match)
    let configuration = SCStreamConfiguration()
    let scale = Double(filter.pointPixelScale)

    configuration.width = Int(filter.contentRect.width * CGFloat(scale))
    configuration.height = Int(filter.contentRect.height * CGFloat(scale))

    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
      throw RunnerFailure(description: "The window's picture could not be encoded.")
    }

    return RunnerAnswer(png: png, scale: scale, width: filter.contentRect.width, height: filter.contentRect.height)
  }
}
