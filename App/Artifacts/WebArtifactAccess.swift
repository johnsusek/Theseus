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

      // AppSource resolves symlinks first, so the check's source covers every spelling of the folder.
      let check = try ManifestCheck(folder: resolved)
      guard check.grants.capabilities.isEmpty, check.grants.unknown.isEmpty, try check.source() == nil else { return nil }
      guard !recorded || registry.approval(of: resolved, check: check) == .on else { return nil }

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
