import SwiftUI

/// A place an artifact's view shows, such as a Viewer tab. A contribution's id is its title unless it is given one.
public protocol Contribution {}

/// A tab in the Viewer showing the artifact's view. With no title, the tab takes the artifact's name.
public struct ViewerTab: Contribution {
  @_spi(Host) public let id: String
  @_spi(Host) public let title: String
  @_spi(Host) public let systemImage: String
  @_spi(Host) public let content: @MainActor () -> AnyView

  public init<Content: View>(_ title: String = "", systemImage: String, id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    self.id = id ?? title
    self.title = title
    self.systemImage = systemImage
    self.content = { AnyView(content()) }
  }
}

/// A list in the project window's sidebar, picked by its own segment above the sidebar, showing the artifact's view.
public struct SidebarList: Contribution {
  @_spi(Host) public let id: String
  @_spi(Host) public let title: String
  @_spi(Host) public let systemImage: String
  @_spi(Host) public let content: @MainActor () -> AnyView

  public init<Content: View>(_ title: String, systemImage: String, id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    self.id = id ?? title
    self.title = title
    self.systemImage = systemImage
    self.content = { AnyView(content()) }
  }
}

/// A window of an app, which runs as its own Mac app. The first opens at launch, titled with the app's name unless it is given a title;
/// the others open from the Window menu and with `theseus.openWindow(id:)`. `.toolbar`, `.navigationTitle` and `.searchable` draw in
/// the window's own toolbar. An artifact shown in Theseus's Viewer has no windows.
public struct AppWindow: Contribution {
  @_spi(Host) public let id: String
  @_spi(Host) public let title: String
  @_spi(Host) public let content: @MainActor () -> AnyView

  public init<Content: View>(_ title: String = "", id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    self.id = id ?? title
    self.title = title
    self.content = { AnyView(content()) }
  }
}

/// The contributions of one `body`, in their order.
public struct ContributionGroup: Contribution {
  let parts: [any Contribution]
}

@resultBuilder
public enum ContributionBuilder {
  public static func buildExpression(_ contribution: some Contribution) -> [any Contribution] { [contribution] }

  public static func buildBlock(_ parts: [any Contribution]...) -> [any Contribution] { parts.flatMap(\.self) }

  public static func buildOptional(_ parts: [any Contribution]?) -> [any Contribution] { parts ?? [] }

  public static func buildEither(first parts: [any Contribution]) -> [any Contribution] { parts }

  public static func buildEither(second parts: [any Contribution]) -> [any Contribution] { parts }

  public static func buildArray(_ parts: [[any Contribution]]) -> [any Contribution] { parts.flatMap(\.self) }

  public static func buildFinalResult(_ parts: [any Contribution]) -> ContributionGroup { ContributionGroup(parts: parts) }
}
