/// Limits consecutive unexplained runner exits. Loading a build does not count as sustained uptime.
public struct ExtensionRecovery: Sendable {
  private var unexplainedExits = 0

  public init() {}

  public mutating func recordExit(uptime: Duration, identified: Bool) -> Bool {
    if identified || uptime >= .seconds(30) { unexplainedExits = 0 }
    if !identified { unexplainedExits += 1 }

    return unexplainedExits >= 3
  }
}
