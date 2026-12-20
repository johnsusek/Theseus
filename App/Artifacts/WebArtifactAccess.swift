import Foundation
import TheseusCore

struct WebArtifactAccess: Sendable {
  let folder: URL
  let registry: ExtensionRegistry

  func validatedFolder() -> URL? {
    let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
    let index = resolved.appending(path: "index.html")
    let indexPath = index.resolvingSymlinksInPath().path

    do {
      let paths = Set([folder.path, resolved.path])
      guard !paths.contains(where: { registry.artifacts[$0]?.shared == true }),
            indexPath.hasPrefix(resolved.path + "/"),
            try index.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }

      let manifest = try Data(contentsOf: LocalArtifact.manifestFile(in: resolved))
      let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants
      guard grants.capabilities.isEmpty, grants.unknown.isEmpty else { return nil }

      for path in paths {
        let location = URL(filePath: path, directoryHint: .isDirectory)
        guard try AppSource.read(appFolder: location) == nil else { return nil }
        guard registry.artifacts[path] == nil || registry.approval(of: location, manifest: manifest) == .on else { return nil }
      }

      return resolved
    } catch {
      return nil
    }
  }

  func hasSameApproval(as prior: WebArtifactAccess, for resolved: URL) -> Bool {
    folder == prior.folder && [folder.path, resolved.path].allSatisfy { registry.artifacts[$0] == prior.registry.artifacts[$0] }
  }
}
