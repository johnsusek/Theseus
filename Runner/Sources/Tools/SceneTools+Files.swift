import AppKit
import UniformTypeIdentifiers
@_spi(Host) import TheseusAppletKit

/// Files Theseus offers and hands to a scene's views that take drops.
extension SceneTools {
  /// The types the view at a point takes, empty for any, or nil when no view there takes one of the `dragged` types.
  func dropTypes(x: Double, y: Double, dragged: [UTType]) throws -> [String]? {
    let (window, point) = try place(x, y)
    return FileDropView.target(point, in: window, dragged: dragged)?.map(\.identifier)
  }

  func drop(_ files: [PickedFile], x: Double, y: Double) throws -> Data {
    let (window, point) = try place(x, y)
    guard FileDropView.drop(files, at: point, in: window) else { throw RunnerFailure(description: "No view takes files where they were dropped.") }

    return Data()
  }

  func endDrag() throws { FileDropView.endDrag(in: try place(0, 0).window) }

  private func place(_ x: Double, _ y: Double) throws -> (window: NSWindow, point: NSPoint) {
    guard let window, let content = window.contentView else { throw RunnerFailure(description: "The tab's view is not on screen in the runner.") }

    return (window, try point(x, y, in: content))
  }
}
