import Foundation

/// The folders Theseus keeps its files in, for the app and the agent alike. Each store names its own file in one of them.
public enum AppPaths {
  /// `~/Library/Application Support/Theseus`, for what the user would lose if it went.
  public static let support = URL.applicationSupportDirectory.appending(path: "Theseus", directoryHint: .isDirectory)
  /// `~/Library/Application Support/Theseus/Agent`, where the agent keeps the workspace of the Dock applets' conversations, apart from
  /// Theseus's own records, launches and drafts.
  public static let agent = support.appending(path: "Agent", directoryHint: .isDirectory)
  /// `~/Library/Caches/net.johnsolo.Theseus`, for what Theseus can build again.
  public static let caches = URL.cachesDirectory.appending(path: "net.johnsolo.Theseus", directoryHint: .isDirectory)
}
