import Foundation

/// Where picture in picture's source window starts, so the picture appears in place: where the system will put its window. The system
/// keeps that window's corner and size across showings, so it is where the window was last time.
enum DesktopPictureFrame {
  static let key = "PrivateDesktopPictureFrame"
  private static let margin = 20.0

  /// `last` is the picture's frame when it last showed, and `screens` the frames of the screens there are now. Before the first
  /// showing, or when `last` is on a screen that is gone, the picture starts in the bottom right corner of `visible`, the main
  /// screen without its menu bar and Dock, a quarter as wide and shaped like `desktop`, the Private Desktop's screen.
  static func start(last: NSRect?, screens: [NSRect], visible: NSRect, desktop: CGSize?) -> NSRect {
    if let last, !last.isEmpty, screens.contains(where: { $0.contains(last) }) { return last }

    var shape = CGSize(width: 16, height: 9)

    if let desktop, desktop.width > 0, desktop.height > 0 { shape = desktop }

    let width = (visible.width / 4).rounded()
    let height = (width * shape.height / shape.width).rounded()
    return NSRect(x: visible.maxX - width - margin, y: visible.minY + margin, width: width, height: height)
  }
}
