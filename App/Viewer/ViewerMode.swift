import Foundation

/// How a Viewer lays out its items: Gallery shows the selected one over a strip of the rest; Grid and List are indexes that fill it.
enum ViewerMode: Int, CaseIterable {
  case gallery, grid, list

  private static let key = "ViewerMode"

  /// The mode every Viewer is in, remembered.
  static var current: ViewerMode {
    get { ViewerMode(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .gallery }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
  }

  var title: LocalizedStringResource { [.viewerModeGallery, .viewerModeGrid, .viewerModeList][rawValue] }
  var symbol: String { ["square.grid.3x1.below.line.grid.1x2", "square.grid.2x2", "list.bullet"][rawValue] }
}
