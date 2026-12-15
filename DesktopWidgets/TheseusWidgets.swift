import SwiftUI
import WidgetKit

@main
struct TheseusWidgets: WidgetBundle {
  var body: some Widget {
    WeeklyBurnWidget()
    FableBurnWidget()
    SessionBurnWidget()
    LargeContextsWidget()
  }
}
