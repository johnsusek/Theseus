import SwiftUI
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// A place an applet's view shows, such as a Viewer tab. A contribution's id is its title unless it is given one.
public protocol Contribution {}

/// A tab in the Viewer showing the applet's view. With no title, the tab takes the applet's name.
public struct ViewerTab: Contribution {
  @_spi(Host) public let mount: Mount
  @_spi(Host) public let content: @MainActor () -> AnyView

  /// Makes a tab with `title` and the SF Symbol `systemImage`. `id`, which `TheseusContext/open(tab:)` takes, defaults to the title.
  public init<Content: View>(_ title: String = "", systemImage: String, id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    mount = Mount(id: id ?? title, title: title, systemImage: systemImage)
    self.content = { AnyView(content()) }
  }
}

/// A list in the project window's sidebar, picked by its own segment above the sidebar, showing the applet's view.
public struct SidebarList: Contribution {
  @_spi(Host) public let mount: Mount
  @_spi(Host) public let content: @MainActor () -> AnyView

  /// Makes a list with `title` and the SF Symbol `systemImage` on its segment. `id`, which `TheseusContext/show(list:)` takes,
  /// defaults to the title.
  public init<Content: View>(_ title: String, systemImage: String, id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    mount = Mount(id: id ?? title, title: title, systemImage: systemImage)
    self.content = { AnyView(content()) }
  }
}

/// A window of an applet that runs in its own process from the Dock. The first opens at launch, titled with the applet's name unless it is given a title;
/// the others open from the Window menu and with `theseus.openWindow(id:)`. `.toolbar`, `.navigationTitle` and `.searchable` draw in
/// the window's own toolbar. An applet shown in Theseus's Viewer has no windows.
public struct AppletWindow: Contribution {
  @_spi(Host) public let mount: Mount
  @_spi(Host) public let content: @MainActor () -> AnyView

  /// Makes a window with `title`. `id`, which `TheseusContext/openWindow(id:)` takes, defaults to the title.
  public init<Content: View>(_ title: String = "", id: String? = nil, @ViewBuilder content: @escaping @MainActor () -> Content) {
    mount = Mount(id: id ?? title, title: title, systemImage: "")
    self.content = { AnyView(content()) }
  }
}

/// The contributions of one `body`, in their order.
public struct ContributionGroup: Contribution {
  let parts: [any Contribution]
}

/// Builds an applet's `body` from the contributions listed in it, with `if`, `switch` and `for` allowed.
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
