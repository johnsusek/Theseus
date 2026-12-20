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
      let recorded = registry.artifacts[ExtensionRegistry.key(for: resolved)] != nil
      // A folder recorded as a native artifact the user did not vouch for stays the user's, so it is not served to Claude's browser.
      guard !recorded || registry.isVouched(resolved),
            indexPath.hasPrefix(resolved.path + "/"),
            try index.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }

      let manifest = try LocalArtifact.manifestData(in: resolved)
      let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants
      guard grants.capabilities.isEmpty, grants.unknown.isEmpty else { return nil }

      for path in Set([folder.path, resolved.path]) {
        guard try AppSource.read(appFolder: URL(filePath: path, directoryHint: .isDirectory)) == nil else { return nil }
      }

      guard !recorded || registry.approval(of: resolved, manifest: manifest) == .on else { return nil }

      return resolved
    } catch {
      return nil
    }
  }

  func hasSameApproval(as prior: WebArtifactAccess, for resolved: URL) -> Bool {
    let key = ExtensionRegistry.key(for: resolved)
    return folder == prior.folder && registry.artifacts[key] == prior.registry.artifacts[key]
  }
}
