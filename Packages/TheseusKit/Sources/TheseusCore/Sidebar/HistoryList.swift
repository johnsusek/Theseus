import ClaudeWorkspace
import Foundation

/// Whether the History page lists a session for a search: an empty one lists every session.
@MainActor
public func matchesHistorySearch(_ session: Session, _ search: String) -> Bool {
  search.isEmpty || session.rowTitle.localizedCaseInsensitiveContains(search) || projectTitle(of: session).localizedCaseInsensitiveContains(search)
}
