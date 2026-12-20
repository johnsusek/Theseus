import Foundation

/// What an artifact may do beyond its own folder, declared under `capabilities` in its artifact.json.
public enum AppCapability: String, CaseIterable, Codable, Sendable {
  /// The window's project, its conversations, their transcripts and events, and sending prompts.
  case conversations
  /// Opening http and https links in the Viewer.
  case open
  /// HTTPS requests to the hosts listed under its `hosts`.
  case fetch
  /// Short questions to Claude with no tools, up to `AskBudget.daily` a day.
  case ask
}

/// The capabilities an artifact's manifest declares, which a running artifact gets once Theseus wrote or the user approved the manifest.
public struct AppGrants: Equatable, Sendable {
  public var capabilities: Set<AppCapability>
  /// Declared names this Theseus does not know, which keep the artifact from opening.
  public var unknown: [String]
  /// The validated hosts `fetch` may reach.
  public var hosts: [String]

  public init(declared: [String: LocalArtifact.Manifest.Options]) {
    capabilities = Set(declared.keys.compactMap(AppCapability.init(rawValue:)))
    unknown = declared.keys.filter { AppCapability(rawValue: $0) == nil }.sorted()
    let listedHosts = declared[AppCapability.fetch.rawValue]?.hosts ?? []

    if listedHosts.allSatisfy(Self.isHost) {
      hosts = listedHosts
    } else {
      capabilities.remove(.fetch)
      unknown.append("invalid fetch hosts")
      hosts = []
    }
  }

  private static func isHost(_ entry: String) -> Bool {
    let wildcard = entry.hasPrefix("*.")
    let host = entry.dropFirst(wildcard ? 2 : 0)
    return isHostName(host) && host.split(separator: ".", omittingEmptySubsequences: false).count >= (wildcard ? 2 : 1)
  }

  /// Whether `host` is lowercase labels of 1 to 63 bytes of a-z, 0-9 and hyphen, none starting or ending with a hyphen, 253 bytes at most.
  static func isHostName(_ host: Substring) -> Bool {
    host.utf8.count <= 253 && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
      !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
        label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
  }

  /// Whether the artifact may make a request that needs `capability`; nil is a request every artifact may make.
  public func allows(_ capability: AppCapability?) -> Bool { capability.map(capabilities.contains) ?? true }
}
