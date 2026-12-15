import AppKit

/// How the Info list and the Organizer draw an MCP server's status: its symbol, tint and word. A connected server has no word, because
/// the green mark says it.
func serverStatusStyle(_ status: String) -> (symbol: String, tint: NSColor, title: String?) {
  switch status {
  case "connected": ("checkmark.circle.fill", .systemGreen, nil)
  case "needs-auth": ("exclamationmark.circle.fill", .systemOrange, String(localized: .projectInfoStatusNeedsAuth))
  case "pending": ("circle.dotted", .secondaryLabelColor, String(localized: .projectInfoStatusPending))
  case "disabled": ("minus.circle", .secondaryLabelColor, String(localized: .projectInfoStatusDisabled))
  default: ("xmark.circle.fill", .systemRed, String(localized: .projectInfoStatusFailed))
  }
}
