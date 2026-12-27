/// The capabilities an applet's manifest declares, which a running applet gets once Theseus wrote or the user approved the manifest.
public struct AppletGrants: Equatable, Sendable {
  /// The declared capabilities this Theseus knows.
  public var capabilities: Set<AppletCapability>
  /// Declared names this Theseus does not know, which keep the applet from opening.
  public var unknown: [String]

  /// Sorts a manifest's `capabilities` into known capabilities and unknown names.
  public init(declared: [String: Library.Item.Manifest.Options]) {
    capabilities = Set(declared.keys.compactMap(AppletCapability.init(rawValue:)))
    unknown = declared.keys.filter { AppletCapability(rawValue: $0) == nil }.sorted()
  }
}
