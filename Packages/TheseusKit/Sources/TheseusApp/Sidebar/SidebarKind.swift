import Foundation
import TheseusCore

/// Which list a project window's sidebar shows, in picker order. The raw value saves the kind.
enum SidebarKind: String, CaseIterable {
  case sessions, files, run, library, triggers, search

  /// The kind's View menu tag: its place in the picker.
  var tag: Int { Self.allCases.firstIndex(of: self) ?? 0 }

  var symbol: String {
    switch self {
    case .sessions: "bubble.left.and.bubble.right"
    case .files: "folder"
    case .run: "play"
    case .triggers: "bolt"
    case .library: "app.grid.2x2"
    case .search: "magnifyingglass"
    }
  }

  var title: String {
    switch self {
    case .sessions: String(localized: SidebarSection.sessionsTitle)
    case .files: String(localized: .sidebarFiles)
    case .triggers: String(localized: .sidebarTriggers)
    case .library: String(localized: .sidebarLibrary)
    case .run: String(localized: .sidebarRun)
    case .search: String(localized: .sidebarSearch)
    }
  }
}
