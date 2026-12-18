import Observation
import SwiftUI

/// What Theseus does for an extension's context, implemented by the runner for each extension it loads.
@_spi(Host)
@MainActor
public protocol ExtensionHost: AnyObject, Sendable {
  func log(_ line: String)
}

/// An extension's way to Theseus, one per extension, shared by its tabs in every window. Views read it as `@Environment(\.theseus)`.
@MainActor @Observable
public final class TheseusContext {
  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?

  @_spi(Host) public init(host: any ExtensionHost) { self.host = host }

  /// The context of a view that the runner did not load, such as a preview, which does nothing.
  nonisolated init() { host = nil }

  /// Adds a line to the extension's console, which Claude reads with read_console_messages. `print` goes to the runner's output,
  /// which nothing reads.
  public func log(_ line: String) { host?.log(line) }
}

extension EnvironmentValues {
  @Entry public var theseus = TheseusContext()
}

@_spi(Host)
extension TheseusExtension {
  /// The Viewer tabs `body` declares, in their order.
  public var viewerTabs: [ViewerTab] {
    let contribution: any Contribution = body

    return ((contribution as? ContributionGroup)?.parts ?? [contribution]).compactMap { $0 as? ViewerTab }
  }
}
