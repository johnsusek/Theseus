import Foundation

/// The string table's symbols are internal to this module, so the widget extension reaches its strings through here.
package enum WidgetStrings {
  package static var weeklyTitle: LocalizedStringResource { .Widgets.widgetWeeklyBurnTitle }
  package static var weeklyShort: LocalizedStringResource { .Widgets.widgetWeeklyBurnShort }
  package static var weeklyDescription: LocalizedStringResource { .Widgets.widgetWeeklyBurnDescription }
  package static var fableTitle: LocalizedStringResource { .Widgets.widgetFableBurnTitle }
  package static var fableDescription: LocalizedStringResource { .Widgets.widgetFableBurnDescription }
  package static var fableNone: LocalizedStringResource { .Widgets.widgetFableBurnNone }
  package static var sessionTitle: LocalizedStringResource { .Widgets.widgetSessionBurnTitle }
  package static var sessionShort: LocalizedStringResource { .Widgets.widgetSessionBurnShort }
  package static var sessionDescription: LocalizedStringResource { .Widgets.widgetSessionBurnDescription }
  package static var largeContextsTitle: LocalizedStringResource { .Widgets.widgetLargeContextsTitle }
  package static var largeContextsDescription: LocalizedStringResource { .Widgets.widgetLargeContextsDescription }
  package static var unavailable: LocalizedStringResource { .Widgets.widgetUnavailable }
}
