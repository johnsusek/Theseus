import AppKit
import SwiftUI

/// Settings from the Settings window, kept in UserDefaults.
@MainActor @Observable
final class GeneralSettings {
  static let shared = GeneralSettings()
  private static let promptSuggestionsKey = "PromptSuggestions"
  private static let allowsBypassPermissionsKey = "AllowsBypassPermissions"
  private static let usesClaudeHelpersKey = "UsesClaudeHelpers"
  private static let usageThresholdColorsKey = "UsageThresholdColors"
  private static let showsShortcutsOnHoldKey = "ShowsShortcutsOnHold"

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  /// The conversation settings popover and the Session menu change it.
  var promptSuggestions = UserDefaults.standard.bool(forKey: promptSuggestionsKey) {
    didSet { UserDefaults.standard.set(promptSuggestions, forKey: Self.promptSuggestionsKey) }
  }

  /// Adds Bypass Permissions to the mode menu. Applies from a conversation's next start or resume.
  var allowsBypassPermissions = UserDefaults.standard.bool(forKey: allowsBypassPermissionsKey) {
    didSet { UserDefaults.standard.set(allowsBypassPermissions, forKey: Self.allowsBypassPermissionsKey) }
  }

  /// Adds the sidebar's Topics grouping and Suggest Archiving, which ask Haiku about the project's sessions.
  var usesClaudeHelpers = UserDefaults.standard.object(forKey: usesClaudeHelpersKey) as? Bool ?? true {
    didSet { UserDefaults.standard.set(usesClaudeHelpers, forKey: Self.usesClaudeHelpersKey) }
  }

  /// Colors the plan usage gauge orange and red as limits near their end. The gauge's context menu changes it.
  var usageThresholdColors = UserDefaults.standard.object(forKey: usageThresholdColorsKey) as? Bool ?? true {
    didSet {
      UserDefaults.standard.set(usageThresholdColors, forKey: Self.usageThresholdColorsKey)
      NotificationCenter.default.post(name: .usageThresholdColorsChanged, object: nil)
    }
  }

  /// Holding Command alone for a second shows every menu shortcut over the window.
  var showsShortcutsOnHold = UserDefaults.standard.object(forKey: showsShortcutsOnHoldKey) as? Bool ?? true {
    didSet { UserDefaults.standard.set(showsShortcutsOnHold, forKey: Self.showsShortcutsOnHoldKey) }
  }
}

extension Notification.Name {
  static let usageThresholdColorsChanged = Notification.Name("UsageThresholdColorsChanged")
}

/// The Settings window: toolbar tabs over grouped forms.
final class SettingsWindowController: NSWindowController {
  static let shared = SettingsWindowController()

  private init() {
    let tabs = NSTabViewController()
    tabs.tabStyle = .toolbar
    tabs.canPropagateSelectedChildViewControllerTitle = true

    let general = NSHostingController(rootView: GeneralPane(settings: .shared))
    general.sizingOptions = .preferredContentSize
    general.title = String(localized: .settingsGeneral)
    let tab = NSTabViewItem(viewController: general)
    tab.label = general.title ?? ""
    tab.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
    tabs.addTabViewItem(tab)

    let window = NSWindow(contentViewController: tabs)
    window.styleMask = [.titled, .closable]
    window.toolbarStyle = .preference
    window.setFrameAutosaveName("Settings")
    super.init(window: window)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

private struct GeneralPane: View {
  @Bindable var settings: GeneralSettings

  var body: some View {
    Form {
      Section {
        Toggle(String(localized: .settingsAllowBypassPermissions), isOn: $settings.allowsBypassPermissions)
      } footer: {
        Text(.settingsAllowBypassPermissionsFooter)
          .foregroundStyle(.secondary)
      }

      Section {
        Toggle(String(localized: .settingsClaudeHelpers), isOn: $settings.usesClaudeHelpers)
      } footer: {
        Text(.settingsClaudeHelpersFooter)
          .foregroundStyle(.secondary)
      }

      Section {
        Toggle(String(localized: .settingsShortcutsOnHold), isOn: $settings.showsShortcutsOnHold)
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
  }
}
