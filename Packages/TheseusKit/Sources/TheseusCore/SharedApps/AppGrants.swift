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
  /// The hosts `fetch` may reach, lowercased.
  public var hosts: [String]

  public init(declared: [String: LocalArtifact.Manifest.Options]) {
    capabilities = Set(declared.keys.compactMap(AppCapability.init(rawValue:)))
    unknown = declared.keys.filter { AppCapability(rawValue: $0) == nil }.sorted()
    hosts = (declared[AppCapability.fetch.rawValue]?.hosts ?? []).map { $0.lowercased() }
  }

  /// Whether the artifact may make a request that needs `capability`; nil is a request every artifact may make.
  public func allows(_ capability: AppCapability?) -> Bool { capability.map(capabilities.contains) ?? true }
}
