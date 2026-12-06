import AppKit
import SwiftUI

/// Settings from the Settings window, kept in UserDefaults.
@MainActor @Observable
final class GeneralSettings {
  static let shared = GeneralSettings()
  private static let promptSuggestionsKey = "PromptSuggestions"

  /// Each suggestion is one more model request, so it starts off. Applies from a conversation's next start or resume.
  var promptSuggestions = UserDefaults.standard.bool(forKey: promptSuggestionsKey) {
    didSet { UserDefaults.standard.set(promptSuggestions, forKey: Self.promptSuggestionsKey) }
  }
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
    let tab = NSTabViewItem(viewController: general)
    tab.label = String(localized: .settingsGeneral)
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
        Toggle(String(localized: .settingsPromptSuggestions), isOn: $settings.promptSuggestions)
      } footer: {
        Text(.settingsPromptSuggestionsFooter)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
  }
}
