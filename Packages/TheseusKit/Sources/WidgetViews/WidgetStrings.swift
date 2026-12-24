import Foundation

/// The string table's symbols are internal to this module, so the widget extension reaches its strings through here.
public enum WidgetStrings {
  /// The weekly burn widget's name.
  public static var weeklyTitle: LocalizedStringResource { .Widgets.widgetWeeklyBurnTitle }
  /// The weekly limit's short title, "Weekly".
  public static var weeklyShort: LocalizedStringResource { .Widgets.widgetWeeklyBurnShort }
  /// The weekly burn widget's description in the widget gallery.
  public static var weeklyDescription: LocalizedStringResource { .Widgets.widgetWeeklyBurnDescription }
  /// The Fable burn widget's name.
  public static var fableTitle: LocalizedStringResource { .Widgets.widgetFableBurnTitle }
  /// The Fable burn widget's description in the widget gallery.
  public static var fableDescription: LocalizedStringResource { .Widgets.widgetFableBurnDescription }
  /// What the Fable burn widget shows when the plan has no Fable limit.
  public static var fableNone: LocalizedStringResource { .Widgets.widgetFableBurnNone }
  /// The 5-hour burn widget's name.
  public static var sessionTitle: LocalizedStringResource { .Widgets.widgetSessionBurnTitle }
  /// The session limit's short title, "5-Hour".
  public static var sessionShort: LocalizedStringResource { .Widgets.widgetSessionBurnShort }
  /// The 5-hour burn widget's description in the widget gallery.
  public static var sessionDescription: LocalizedStringResource { .Widgets.widgetSessionBurnDescription }
  /// The large contexts widget's name.
  public static var largeContextsTitle: LocalizedStringResource { .Widgets.widgetLargeContextsTitle }
  /// The large contexts widget's description in the widget gallery.
  public static var largeContextsDescription: LocalizedStringResource { .Widgets.widgetLargeContextsDescription }
  /// What a widget shows when it cannot read the stats snapshot.
  public static var unavailable: LocalizedStringResource { .Widgets.widgetUnavailable }
}
