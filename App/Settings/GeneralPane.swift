import SwiftUI

/// Switches that apply app-wide. Allow Bypass Permissions goes last, since it is the one that can cause harm.
struct GeneralPane: View {
  @Bindable var settings: GeneralSettings

  var body: some View {
    Form {
      Section {
        Toggle(String(localized: .settingsPromptSuggestions), isOn: $settings.promptSuggestions)
      } footer: {
        Text(.conversationSettingsPromptSuggestionsHelp)
          .foregroundStyle(.secondary)
      }

      Section {
        Toggle(String(localized: .settingsClaudeHelpers), isOn: $settings.usesClaudeHelpers)
      } footer: {
        Text(.settingsClaudeHelpersFooter)
          .foregroundStyle(.secondary)
      }

      Section {
        Toggle(String(localized: .settingsMenuOverlay), isOn: $settings.showsMenuOverlay)
      }

      Section {
        Toggle(String(localized: .settingsAllowBypassPermissions), isOn: $settings.allowsBypassPermissions)
      } footer: {
        Text(.settingsAllowBypassPermissionsFooter)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
  }
}
