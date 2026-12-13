import AppKit
import ClaudeEngine
import SwiftUI

/// Settings from the Settings window, kept in UserDefaults.
@MainActor @Observable
final class GeneralSettings {
  static let shared = GeneralSettings()
  private static let promptSuggestionsKey = "PromptSuggestions"
  private static let allowsBypassPermissionsKey = "AllowsBypassPermissions"
  private static let usageThresholdColorsKey = "UsageThresholdColors"
  private static let showsMenuOverlayKey = "ShowsMenuOverlay"

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  var promptSuggestions = UserDefaults.standard.bool(forKey: promptSuggestionsKey) {
    didSet { UserDefaults.standard.set(promptSuggestions, forKey: Self.promptSuggestionsKey) }
  }

  /// Adds Bypass Permissions to the mode menu. Applies from a conversation's next start or resume.
  var allowsBypassPermissions = UserDefaults.standard.bool(forKey: allowsBypassPermissionsKey) {
    didSet { UserDefaults.standard.set(allowsBypassPermissions, forKey: Self.allowsBypassPermissionsKey) }
  }

  /// Colors the plan usage gauge orange and red as limits near their end. The gauge's context menu changes it.
  var usageThresholdColors = UserDefaults.standard.object(forKey: usageThresholdColorsKey) as? Bool ?? true {
    didSet {
      UserDefaults.standard.set(usageThresholdColors, forKey: Self.usageThresholdColorsKey)
      NotificationCenter.default.post(name: .usageThresholdColorsChanged, object: nil)
    }
  }

  /// Holding Command or Control alone for a second shows the menu commands over the window.
  var showsMenuOverlay = UserDefaults.standard.object(forKey: showsMenuOverlayKey) as? Bool ?? true {
    didSet { UserDefaults.standard.set(showsMenuOverlay, forKey: Self.showsMenuOverlayKey) }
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

extension Notification.Name {
  static let usageThresholdColorsChanged = Notification.Name("UsageThresholdColorsChanged")
}

/// The Settings window's tabs, in order.
enum SettingsTab: Int {
  case general, account, favorites
}

/// The Settings window: toolbar tabs over grouped forms.
final class SettingsWindowController: NSWindowController {
  private let tabs = NSTabViewController()

  init(app: AppDelegate) {
    tabs.tabStyle = .toolbar
    tabs.canPropagateSelectedChildViewControllerTitle = true
    tabs.tabViewItems = [
      Self.tab(Self.hosted(GeneralPane(settings: .shared)), .settingsGeneral, "gearshape"),
      Self.tab(Self.hosted(AccountPane(app: app, settings: .shared)), .settingsAccount, "person.crop.circle"),
      Self.tab(FavoritesPane(), .settingsFavorites, "star")
    ]

    let window = NSWindow(contentViewController: tabs)
    window.styleMask = [.titled, .closable]
    window.toolbarStyle = .preference
    window.setFrameAutosaveName("Settings")
    super.init(window: window)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  func show(_ tab: SettingsTab) {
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
