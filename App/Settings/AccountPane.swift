import AppKit
import SwiftUI
import TheseusUI

/// The plan limits as the usage gauge's popover lists them, then the gauge's colors and a link to the account on claude.ai.
/// Showing the pane reads the limits again through the first running conversation.
struct AccountPane: View {
  let app: AppDelegate
  @Bindable var settings: GeneralSettings

  var body: some View {
    let meter = PlanMeter(app.workspace.planUsage, balance: app.workspace.creditBalance)

    Form {
      if !meter.limits.isEmpty {
        Section {
          MeterList(header: meter.header, rows: meter.rows(burn: meter.creditsBurn()))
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
    .task { await app.conversations.lazy.compactMap(\.session?.live).first?.readPlanUsage() }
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
