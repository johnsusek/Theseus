import AppKit
import TheseusCore
import TheseusUI

/// Every artifact the app knows: each project's, as its file discovery finds them, and the library's. Observable, so the Artifacts
/// row's badge and the window's subtitle follow it.
@MainActor @Observable
final class ArtifactsListing {
  @ObservationIgnored private let services: AppServices
  @ObservationIgnored private var dating: Task<Void, Never>?
  private(set) var all: [ListedArtifact] = []
  /// When each artifact's folder last changed, by its key.
  private(set) var updated: [String: Date] = [:]

  init(services: AppServices) {
    self.services = services
    keepCurrent(self) { listing in listing.collect() }
  }

  private func collect() {
    let projects = services.workspace.projects.map { ProjectArtifacts(path: $0.path, name: $0.name, artifacts: services.files(in: $0.path).artifacts ?? []) }
    let found = listedArtifacts(projects, library: services.extensionLoader.libraryArtifacts)
    guard found != all else { return }

    all = found
    readDates()
  }

  /// Reads when each folder last changed, off the main thread; a newer read replaces one still running.
  func readDates() {
    let folders = all.map { ($0.key, $0.folder) }
    dating?.cancel()
    dating = Task { [weak self] in
      let dates = await Task.detached(priority: .utility) {
        Dictionary(folders.compactMap { key, folder in lastChange(of: folder).map { (key, $0) } }) { first, _ in first }
      }.value

      guard let self, !Task.isCancelled, updated != dates else { return }

      updated = dates
    }
  }
}
