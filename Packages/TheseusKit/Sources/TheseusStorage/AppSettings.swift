import Foundation

/// Theseus's preferences in UserDefaults, every key named once. A property list value is kept as it is; a key that `isJSON` holds
/// any Codable value as JSON data. Settings belong to the UI, so they are read and written on the main actor.
@MainActor
public struct AppSettings {
  /// A setting's key, which names its UserDefaults entry and says whether it holds JSON.
  public enum Key: Sendable, Equatable {
    /// Whether the prompt suggests a next prompt after a turn.
    case promptSuggestions
    /// Whether a double nod in AirPods allows the permission request on screen and a double shake denies it.
    case headGestures
    /// Whether a link clicked in the transcript opens in its default app, and Command-click in the Viewer.
    case linksOpenExternally
    /// Whether the sidebar's lists, and the Viewer, show in windows of their own instead of in each project window.
    case sidebarDetached, viewerDetached
    /// The keys of the sidebar lists hidden from the picker, sorted.
    case sidebarHiddenLists
    /// The keys of the sidebar lists whose own windows are open, sorted.
    case sidebarOpenLists
    /// The keys of the prompt row's controls hidden from its context menu, sorted.
    case promptHiddenControls
    /// The transcript's font size in points, and its lenses' image size as a step.
    case transcriptFontSize, lensImageSize
    /// The size of the icons on the Viewer's Start Page, in points.
    case viewerHomeIconSize
    /// The Projects window's `ProjectsStyle`, as JSON.
    case projectsStyle
    /// The Projects window Library pane's `LibraryOrder`, as JSON.
    case projectsLibraryOrder
    /// The project windows' `SavedWindows`, as JSON.
    case windows
    /// The values last given to each project's tasks, by project path, task and variable, as JSON.
    case taskValues

    var name: String {
      switch self {
      case .promptSuggestions: "PromptSuggestions"
      case .headGestures: "HeadGestures"
      case .linksOpenExternally: "LinksOpenExternally"
      case .sidebarDetached: "SidebarDetached"
      case .viewerDetached: "ViewerDetached"
      case .sidebarHiddenLists: "SidebarHiddenLists"
      case .sidebarOpenLists: "SidebarOpenLists"
      case .promptHiddenControls: "PromptHiddenControls"
      case .transcriptFontSize: "TranscriptFontSize"
      case .lensImageSize: "LensImageSize"
      case .viewerHomeIconSize: "ViewerHomeIconSize"
      case .projectsStyle: "ProjectsStyle"
      case .projectsLibraryOrder: "ProjectsLibraryOrder"
      case .windows: "Windows"
      case .taskValues: "TaskValues"
      }
    }

    var isJSON: Bool { [.projectsStyle, .projectsLibraryOrder, .windows, .taskValues].contains(self) }
  }

  /// The settings in the standard UserDefaults.
  public static let shared = AppSettings(.standard)
  private let defaults: UserDefaults

  /// Settings kept in `defaults`, such as a suite of its own in tests.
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
