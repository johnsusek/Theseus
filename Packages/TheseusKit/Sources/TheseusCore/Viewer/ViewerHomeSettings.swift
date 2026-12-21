import Foundation
import TheseusStorage

/// The start page's icon size every window draws, kept in UserDefaults and set by any start page's slider.
@MainActor @Observable
public final class ViewerHomeSettings {
  public static let shared = ViewerHomeSettings()

  public var iconSize = AppSettings.shared.read(.viewerHomeIconSize) ?? 64.0 {
    didSet { AppSettings.shared.write(iconSize, .viewerHomeIconSize) }
  }

  private init() {}
}
