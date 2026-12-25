import AppKit
import SwiftUI
import TheseusUI

/// The Settings window: toolbar tabs for the General pane and for the servers whose models a new conversation can run on.
public final class SettingsWindowController: NSWindowController {
  private let savedFrame: SavedFrame

  public init(services: AppServices) {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    tabs.canPropagateSelectedChildViewControllerTitle = true
    tabs.tabViewItems = [
      Self.tab(GeneralPane(services: services), .settingsGeneral, "gearshape"),
      Self.tab(ModelsPane(services: services).frame(width: 760, height: 520), .settingsModels, "cpu")
    ]

    let window = NSWindow(contentViewController: tabs)
    window.styleMask = [.titled, .closable, .miniaturizable]
    window.toolbarStyle = .preference
    window.tabbingMode = .disallowed
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    savedFrame = SavedFrame(window, name: "Settings")

    if !savedFrame.restore() { window.center() }

    super.init(window: window)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SettingsWindowController is built in code") }

  /// A pane whose size the window takes while its tab is selected.
  private static func tab(_ pane: some View, _ title: LocalizedStringResource, _ symbol: String) -> NSTabViewItem {
    let host = NSHostingController(rootView: pane)
    host.sizingOptions = .preferredContentSize
    host.title = String(localized: title)
    let item = NSTabViewItem(viewController: host)
    item.label = String(localized: title)
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    return item
  }
}
