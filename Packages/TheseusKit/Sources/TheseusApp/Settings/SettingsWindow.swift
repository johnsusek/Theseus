import AppKit
import ClaudeEngine
import SwiftUI
import TheseusStorage

/// Settings from the Settings window, kept in UserDefaults.
@MainActor @Observable
public final class GeneralSettings {
  public static let shared = GeneralSettings()

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  public internal(set) var promptSuggestions = AppSettings.shared.read(.promptSuggestions) ?? false {
    didSet { AppSettings.shared.write(promptSuggestions, .promptSuggestions) }
  }

  /// Adds Bypass Permissions to the mode menu. Applies from a conversation's next start or resume.
  var allowsBypassPermissions = AppSettings.shared.read(.allowsBypassPermissions) ?? false {
    didSet { AppSettings.shared.write(allowsBypassPermissions, .allowsBypassPermissions) }
  }

  /// Colors the plan usage gauge orange and red as limits near their end. The gauge's context menu changes it.
  var usageThresholdColors = AppSettings.shared.read(.usageThresholdColors) ?? true {
    didSet { AppSettings.shared.write(usageThresholdColors, .usageThresholdColors) }
  }

  /// Every launch turns on the task tools, leaves thinking text out as the desktop app does, and offers Bypass when Settings allows it.
  /// A conversation saved in Bypass after Settings stopped allowing it starts in Ask instead, since the CLI would refuse the mode.
  static func configureLaunch(_ options: inout SessionOptions) {
    options.enableTaskTools = true
    options.thinkingDisplay = .omitted

    if shared.allowsBypassPermissions { return options.extraArguments.append("--allow-dangerously-skip-permissions") }

    if options.permissionMode == .bypassPermissions { options.permissionMode = .default }
  }
}

/// The Settings window's tabs, in order.
public enum SettingsTab: Int {
  case general, account, bookmarks, artifacts, models
}

/// The Settings window: toolbar tabs over grouped forms.
public final class SettingsWindowController: NSWindowController {
  private let tabs = NSTabViewController()

  public init(services: AppServices) {
    tabs.tabStyle = .toolbar
    tabs.canPropagateSelectedChildViewControllerTitle = true
    tabs.tabViewItems = [
      Self.tab(Self.hosted(GeneralPane(settings: .shared)), .settingsGeneral, "gearshape"),
      Self.tab(Self.hosted(AccountPane(services: services, settings: .shared)), .settingsAccount, "person.crop.circle"),
      Self.tab(BookmarksPane(services: services), .menuBookmarks, "bookmark"),
      Self.tab(Self.hosted(ArtifactsPane(services: services)), .settingsArtifacts, "fossil.shell"),
      Self.tab(Self.hosted(ModelsPane(services: services)), .settingsModels, "cpu")
    ]

    let window = NSWindow(contentViewController: tabs)
    window.styleMask = [.titled, .closable]
    window.toolbarStyle = .preference
    window.setFrameAutosaveName("Settings")
    super.init(window: window)
  }

  public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  public func show(_ tab: SettingsTab) {
    tabs.selectedTabViewItemIndex = tab.rawValue
    showWindow(nil)
  }

  private static func tab(_ controller: NSViewController, _ title: LocalizedStringResource, _ symbol: String) -> NSTabViewItem {
    controller.title = String(localized: title)
    let item = NSTabViewItem(viewController: controller)
    item.label = controller.title ?? ""
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    return item
  }

  /// A SwiftUI pane whose window follows its height.
  private static func hosted(_ pane: some View) -> NSViewController {
    let host = NSHostingController(rootView: pane)
    host.sizingOptions = .preferredContentSize
    return host
  }
}
