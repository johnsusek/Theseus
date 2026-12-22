import AppKit
import StatsSnapshot
import SwiftUI
import TheseusUI

/// The plan limits as the usage gauge's popover lists them, then the gauge's colors and a link to the account on claude.ai.
/// Showing the pane reads the limits again through the first running conversation.
struct AccountPane: View {
  let services: AppServices
  @Bindable var settings: GeneralSettings
  /// `creditsBurn` reads the usage history file, so it runs once per usage update, not on every body pass.
  @State private var burn: CreditsBurn?

  var body: some View {
    let meter = PlanMeter(services.accountUsage.planUsage, plan: services.accountUsage.planName, balance: services.accountUsage.creditBalance)

    Form {
      if !meter.limits.isEmpty {
        Section {
          MeterList(header: meter.header, rows: meter.rows(burn: burn))
        }
      }

      Section {
        Toggle(String(localized: .promptThresholdColors), isOn: $settings.usageThresholdColors)
      }

      Section {
        Button(String(localized: .settingsManageAccount)) { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/account")!) }
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
    .onChange(of: meter.isOnCredits ? meter.summary : nil, initial: true) { burn = meter.creditsBurn() }
    .task { await services.windows.conversations.lazy.compactMap(\.session?.live).first?.readPlanUsage() }
  }
}

/// A `MeterListController` laid out to the width of its form row.
private struct MeterList: NSViewControllerRepresentable {
  var header: String
  var rows: [MeterRow]

  func makeNSViewController(context: Context) -> MeterListController {
    let list = MeterListController()
    list.insets = NSEdgeInsetsZero
    list.action = MeterListAction(title: String(localized: .planUsageSeeAll), symbol: "arrow.right") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
    return list
  }

  func updateNSViewController(_ list: MeterListController, context: Context) {
    list.header = header
    list.rows = rows
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsViewController list: MeterListController, context: Context) -> CGSize? {
    list.width = proposal.width ?? list.width
    return list.view.fittingSize
  }
}
