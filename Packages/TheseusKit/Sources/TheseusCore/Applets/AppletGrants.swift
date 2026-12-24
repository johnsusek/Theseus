/// The capabilities an applet's manifest declares, which a running applet gets once Theseus wrote or the user approved the manifest.
public struct AppletGrants: Equatable, Sendable {
  /// The declared capabilities this Theseus knows; `fetch` is left out when a listed host is invalid.
  public var capabilities: Set<AppletCapability>
  /// Declared names this Theseus does not know, which keep the applet from opening.
  public var unknown: [String]
  /// The validated hosts `fetch` may reach.
  public var hosts: [String]

  /// Sorts a manifest's `capabilities` into known capabilities, unknown names and `fetch` hosts. An invalid host drops `fetch` and
  /// adds an unknown entry, so the manifest is never approved.
  public init(declared: [String: LocalArtifact.Manifest.Options]) {
    capabilities = Set(declared.keys.compactMap(AppletCapability.init(rawValue:)))
    unknown = declared.keys.filter { AppletCapability(rawValue: $0) == nil }.sorted()
    let listedHosts = declared[AppletCapability.fetch.rawValue]?.hosts ?? []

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

  /// Whether the applet may make a request that needs `capability`; nil is a request every applet may make.
  public func allows(_ capability: AppletCapability?) -> Bool { capability.map(capabilities.contains) ?? true }
}
