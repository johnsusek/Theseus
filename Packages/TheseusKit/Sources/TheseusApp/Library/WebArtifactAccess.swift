import Foundation
import TheseusCore

/// A folder an `artifact://` address names and the registry as saved when the request came in, so the folder can be checked off the
/// main actor and the main actor can then confirm the decision still stands.
struct WebArtifactAccess: Sendable {
  let folder: URL
  let registry: LibraryRegistry

  /// The real folder to serve the page from, nil when the registry refuses it.
  func mayServe() -> URL? { registry.mayServe(folder, as: .page) }

  func hasSameApproval(as prior: WebArtifactAccess, for resolved: URL) -> Bool {
    let key = LibraryRegistry.key(for: resolved)
    return folder == prior.folder && registry.entries[key] == prior.registry.entries[key]
  }
}
