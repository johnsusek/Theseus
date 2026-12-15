import AppKit

/// How the Info list and the Organizer draw an MCP server's status: its mark and word. A connected server has no word, because the
/// green mark says it; a connecting one's waves move.
func serverStatusStyle(_ status: String) -> (mark: Mark, title: String?) {
  switch status {
  case "connected": (Mark(symbol: "checkmark.circle.fill", tint: .systemGreen), nil)
  case "needs-auth": (Mark(symbol: "exclamationmark.circle.fill", tint: .systemOrange), String(localized: .projectInfoStatusNeedsAuth))
  case "pending": (Mark(symbol: "dot.radiowaves.left.and.right", motion: .cumulative), String(localized: .projectInfoStatusPending))
  case "disabled": (Mark(symbol: "minus.circle"), String(localized: .projectInfoStatusDisabled))
  default: (Mark(symbol: "xmark.circle.fill", tint: .systemRed), String(localized: .projectInfoStatusFailed))
  }
}
