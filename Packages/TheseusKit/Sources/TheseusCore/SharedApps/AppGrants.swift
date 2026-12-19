import Foundation

/// What an artifact may do beyond its own folder, declared under `capabilities` in its artifact.json.
public enum AppCapability: String, CaseIterable, Codable, Sendable {
  /// The window's project, its conversations, their transcripts and events, and sending prompts.
  case conversations
}

/// The capabilities an artifact's manifest declares, which a running artifact gets once Theseus wrote or the user approved the manifest.
public struct AppGrants: Equatable, Sendable {
  public var capabilities: Set<AppCapability>
  /// Declared names this Theseus does not know, which keep the artifact from opening.
  public var unknown: [String]

  public init(declared: some Sequence<String>) {
    capabilities = Set(declared.compactMap(AppCapability.init(rawValue:)))
    unknown = declared.filter { AppCapability(rawValue: $0) == nil }.sorted()
  }

  /// Whether the artifact may make a request that needs `capability`; nil is a request every artifact may make.
  public func allows(_ capability: AppCapability?) -> Bool { capability.map(capabilities.contains) ?? true }
}
