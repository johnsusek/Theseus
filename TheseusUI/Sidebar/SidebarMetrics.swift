import AppKit
import TheseusCore

extension SidebarStyle {
  package func textPoints(_ size: NSTableView.RowSizeStyle) -> Double { titleOnly ? sidebarMetrics(size).textPoints : 13 }
}

/// The text points and row height Finder and Safari give sidebar rows at `size`, a table's effective row size style, which follows the
/// sidebar size picked in System Settings > Appearance.
package func sidebarMetrics(_ size: NSTableView.RowSizeStyle) -> (textPoints: Double, rowHeight: Double) {
  switch size {
  case .small: (11, 24)
  case .large: (15, 40)
  default: (13, 32)
  }
}
