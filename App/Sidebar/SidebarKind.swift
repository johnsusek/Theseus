import Foundation
import TheseusCore
import TheseusUI

/// Which list a project window's sidebar shows: a built-in one, or an extension's by its address.
enum SidebarKind: Hashable {
  case sessions, files, run, triggers, artifacts, search, memories, skills
  case extensionList(ExtensionAddress)

  /// The built-in lists in picker order. View menu items tag each by its index here.
  static let builtIns: [SidebarKind] = [.sessions, .files, .run, .triggers, .artifacts, .search, .memories, .skills]

  /// What saves the kind: a built-in's case name, or an extension list's address.
  var key: String {
    guard case .extensionList(let address) = self else { return "\(self)" }

    return address.url.absoluteString
  }

  init?(key: String) {
    if let builtIn = Self.builtIns.first(where: { $0.key == key }) {
      self = builtIn
      return
    }

    guard let address = ExtensionAddress(key) else { return nil }

    self = .extensionList(address)
  }

  /// A built-in's View menu tag, -1 for an extension list, which has no menu item.
  var tag: Int { Self.builtIns.firstIndex(of: self) ?? -1 }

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
    case .extensionList: "puzzlepiece.extension"
    }
  }

  /// Run and Search have handfuls of rows or take the toolbar's query; an extension's list draws its own field if it wants one.
  var hasFilterBar: Bool {
    switch self {
    case .run, .search, .extensionList: false
    default: true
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
    case .extensionList(let address): address.tab
    }
  }
}
