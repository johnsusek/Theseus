import Foundation
import TheseusCore

/// Which list a project window's sidebar shows, in picker order. The raw value saves the kind.
enum SidebarKind: String, CaseIterable {
  case sessions, files, run, triggers, artifacts, search, memories, skills

  /// The kind's View menu tag: its place in the picker.
  var tag: Int { Self.allCases.firstIndex(of: self) ?? 0 }

  var symbol: String {
    switch self {
    case .sessions: "bubble.left.and.bubble.right"
    case .files: "folder"
    case .run: "play"
    case .triggers: "bolt"
    case .artifacts: "fossil.shell"
    case .search: "magnifyingglass"
    case .memories: "brain"
    case .skills: "graduationcap"
    }
  }

  var title: String {
    switch self {
    case .sessions: String(localized: SidebarSection.sessionsTitle)
    case .files: String(localized: .sidebarFiles)
    case .triggers: String(localized: .sidebarTriggers)
    case .memories: String(localized: .sidebarMemories)
    case .artifacts: String(localized: .sidebarArtifacts)
    case .run: String(localized: .sidebarRun)
    case .search: String(localized: .sidebarSearch)
    case .skills: String(localized: .sidebarSkills)
    }
  }
}
