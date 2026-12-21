import Foundation

/// Theseus's preferences in UserDefaults, every key named once. A property list value is kept as it is; a key that `isJSON` holds
/// any Codable value as JSON data. Settings belong to the UI, so they are read and written on the main actor.
@MainActor
public struct AppSettings {
  public enum Key: Sendable, Equatable {
    case promptSuggestions, allowsBypassPermissions, usageThresholdColors
    /// The session sidebar's `SidebarStyle`, as JSON.
    case sidebarStyle
    case showsSidebarFilterBar
    /// The keys of the sidebar lists hidden from the picker, sorted.
    case sidebarHiddenLists
    case transcriptFontSize, activityImageSize
    case viewerHomeIconSize
    /// Transcript level raw values by session id.
    case transcriptLevelOverrides
    /// One project's sidebar filters and transcript level as a dictionary, by the project folder's path.
    case projectView(path: String)
    /// The Projects window's `ProjectsStyle`, as JSON.
    case projectsStyle
    /// The Projects window Artifacts pane's `ArtifactOrder`, as JSON.
    case projectsArtifactsOrder
    /// The project windows' `SavedWindows`, as JSON.
    case windows

    var name: String {
      switch self {
      case .promptSuggestions: "PromptSuggestions"
      case .allowsBypassPermissions: "AllowsBypassPermissions"
      case .usageThresholdColors: "UsageThresholdColors"
      case .sidebarStyle: "SidebarStyle"
      case .showsSidebarFilterBar: "ShowsSidebarFilterBar"
      case .sidebarHiddenLists: "SidebarHiddenLists"
      case .transcriptFontSize: "TranscriptFontSize"
      case .activityImageSize: "ActivityImageSize"
      case .viewerHomeIconSize: "ViewerHomeIconSize"
      case .transcriptLevelOverrides: "TranscriptLevelOverrides"
      case .projectView(let path): "ProjectViewSettings \(path)"
      case .projectsStyle: "ProjectsStyle"
      case .projectsArtifactsOrder: "ProjectsArtifactsOrder"
      case .windows: "Windows"
      }
    }

    var isJSON: Bool { [.sidebarStyle, .projectsStyle, .projectsArtifactsOrder, .windows].contains(self) }
  }

  public static let shared = AppSettings(.standard)
  private let defaults: UserDefaults

  public init(_ defaults: UserDefaults) { self.defaults = defaults }

  /// Nil when nothing is stored under `key`, or what is stored is not a `Value`. JSON that does not decode is logged.
  public func read<Value>(_ key: Key) -> Value? {
    guard key.isJSON else { return defaults.object(forKey: key.name) as? Value }

    guard let data = defaults.data(forKey: key.name) else { return nil }

    guard let type = Value.self as? any Decodable.Type else {
      log.error("Setting \(key.name, privacy: .public) is JSON, but \(Value.self) is not Decodable")
      return nil
    }

    do {
      return try JSONDecoder().decode(type, from: data) as? Value
    } catch {
      log.error("Saved setting \(key.name, privacy: .public) unreadable, using the default: \(error)")
      return nil
    }
  }

  /// `value` is a property list value, or Encodable for a JSON key.
  public func write(_ value: Any, _ key: Key) {
    guard key.isJSON else { return defaults.set(value, forKey: key.name) }

    guard let value = value as? any Encodable else {
      log.error("Setting \(key.name, privacy: .public) is JSON, but \(type(of: value)) is not Encodable")
      return
    }

    do {
      defaults.set(try JSONEncoder().encode(value), forKey: key.name)
    } catch {
      log.error("Setting \(key.name, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
    }
  }
}
