import Foundation

/// The start page's icon size every window draws, kept in UserDefaults and set by any start page's slider.
@MainActor @Observable
public final class ViewerHomeSettings {
  public static let shared = ViewerHomeSettings()
  private static let key = "ViewerHomeIconSize"

  public var iconSize = UserDefaults.standard.object(forKey: key) as? Double ?? 64 {
    didSet { UserDefaults.standard.set(iconSize, forKey: Self.key) }
  }

  private init() {}
}
