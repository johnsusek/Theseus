import SwiftUI

/// The Settings window's General pane.
struct GeneralPane: View {
  let services: AppServices

  var body: some View {
    Form {
      Toggle(String(localized: .settingsLinksOpenExternally), isOn: Binding(get: { GeneralSettings.shared.linksOpenExternally }, set: { GeneralSettings.shared.linksOpenExternally = $0 }))
        .help(String(localized: .settingsLinksOpenExternallyHelp))

      Toggle(String(localized: .settingsHeadGestures), isOn: Binding(get: { GeneralSettings.shared.headGestures }, set: { _ in services.headGestures.toggle() }))
        .help(String(localized: .settingsHeadGesturesHelp))
        .disabled(!services.headGestures.isAvailable)
    }
    .formStyle(.grouped)
    .frame(width: 560)
    .fixedSize(horizontal: false, vertical: true)
  }
}
