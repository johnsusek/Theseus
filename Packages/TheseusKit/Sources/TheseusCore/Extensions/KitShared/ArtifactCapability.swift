import Foundation

/// What an artifact may do beyond its own folder, declared by its raw value under `capabilities` in its artifact.json. TheseusCore and
/// the extension kit both compile this file, so Theseus, the runner and the kit name every capability alike; the kit shows it only to
/// its host.
#if !SWIFT_PACKAGE
@_spi(Host)
#endif
public enum ArtifactCapability: String, CaseIterable, Codable, Sendable {
  /// The window's project, its conversations, their transcripts and events, and sending prompts.
  case conversations
  /// Opening http and https links in the Viewer.
  case open
  /// HTTPS requests to the hosts listed under its `hosts`.
  case fetch
  /// Short questions to Claude with no tools, up to `AskBudget.daily` a day.
  case ask
}
