import AppKit
import ClaudeWorkspace

/// The Account menu: every plan limit as a row of dots with its percent and reset time, then a link to the account settings on claude.ai.
/// Opening it reads the limits again and refills the open menu when they arrive.
@MainActor
final class AccountMenuDelegate: NSObject, NSMenuDelegate {
  private let workspace: Workspace

  init(workspace: Workspace) {
    self.workspace = workspace
  }

  func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

  func menuWillOpen(_ menu: NSMenu) {
    let front = [NSApp.keyWindow, NSApp.mainWindow].compactMap(\.self)
    let live = (front.isEmpty ? NSApp.orderedWindows : front).lazy.compactMap { ($0.windowController as? ProjectWindowController)?.current?.session?.live }.first

    guard let live else { return }

    Task { [weak self, weak menu] in
      await live.readPlanUsage()

      guard let self, let menu else { return }

      fill(menu)
    }
  }

  private func fill(_ menu: NSMenu) {
    let meter = PlanMeter(workspace.planUsage)
    let settings = NSMenuItem(title: String(localized: .menuAccountSettings), action: #selector(openSettings(_:)), keyEquivalent: "")
    settings.target = self

    guard !meter.limits.isEmpty else {
      menu.items = [settings]
      return
    }

    let limits = meter.rows().map { row in
      let item = NSMenuItem(title: row.title, action: #selector(openUsage(_:)), keyEquivalent: "")
      item.target = self
      item.subtitle = row.detail
      item.badge = NSMenuItemBadge(string: row.value)
      item.image = usageDots(row.fraction ?? 0, color: row.level.color, label: row.value)
      return item
    }

    menu.items = [.sectionHeader(title: meter.header)] + limits + [.separator(), settings]
  }

  @objc private func openUsage(_ sender: Any?) { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
  @objc private func openSettings(_ sender: Any?) { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/account")!) }
}

/// Ten dots, as many filled with `color` as tenths of `fraction` are used, rounded up so that any use shows. Drawn when shown, so the
/// colors follow the appearance.
@MainActor
func usageDots(_ fraction: Double, color: NSColor, label: String) -> NSImage {
  let count = 10
  let diameter = 6.0
  let gap = 2.0
  let filled = Int((min(max(fraction, 0), 1) * Double(count)).rounded(.up))

  let image = NSImage(size: NSSize(width: Double(count) * diameter + Double(count - 1) * gap, height: 12), flipped: false) { rect in
    for index in 0..<count {
      let dot = NSRect(x: Double(index) * (diameter + gap), y: (rect.height - diameter) / 2, width: diameter, height: diameter)
      (index < filled ? color : NSColor.tertiaryLabelColor).setFill()
      NSBezierPath(ovalIn: dot).fill()
    }

    return true
  }

  image.accessibilityDescription = label
  return image
}
