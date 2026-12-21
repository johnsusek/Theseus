import Foundation

/// The string table's symbols are internal to this module, so the widget extension reaches its strings through here.
public enum WidgetStrings {
  public static var weeklyTitle: LocalizedStringResource { .Widgets.widgetWeeklyBurnTitle }
  public static var weeklyShort: LocalizedStringResource { .Widgets.widgetWeeklyBurnShort }
  public static var weeklyDescription: LocalizedStringResource { .Widgets.widgetWeeklyBurnDescription }
  public static var fableTitle: LocalizedStringResource { .Widgets.widgetFableBurnTitle }
  public static var fableDescription: LocalizedStringResource { .Widgets.widgetFableBurnDescription }
  public static var fableNone: LocalizedStringResource { .Widgets.widgetFableBurnNone }
  public static var sessionTitle: LocalizedStringResource { .Widgets.widgetSessionBurnTitle }
  public static var sessionShort: LocalizedStringResource { .Widgets.widgetSessionBurnShort }
  public static var sessionDescription: LocalizedStringResource { .Widgets.widgetSessionBurnDescription }
  public static var largeContextsTitle: LocalizedStringResource { .Widgets.widgetLargeContextsTitle }
  public static var largeContextsDescription: LocalizedStringResource { .Widgets.widgetLargeContextsDescription }
  public static var unavailable: LocalizedStringResource { .Widgets.widgetUnavailable }
}
