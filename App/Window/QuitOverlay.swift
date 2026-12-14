import AppKit

/// The dark HUD shown while quitting waits for the `claude` processes and dev servers to stop, centered over the front window.
@MainActor
func showQuitOverlay() -> NSPanel {
  let size = NSSize(width: 160, height: 120)
  let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  panel.isOpaque = false
  panel.backgroundColor = .clear
  panel.hasShadow = true
  panel.level = .floating
  panel.hidesOnDeactivate = false
  panel.ignoresMouseEvents = true
  panel.appearance = NSAppearance(named: .darkAqua)

  let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
  background.material = .hudWindow
  background.blendingMode = .behindWindow
  background.state = .active
  background.wantsLayer = true
  background.layer?.cornerRadius = 16
  background.layer?.masksToBounds = true

  let spinner = NSProgressIndicator()
  spinner.style = .spinning
  spinner.controlSize = .regular
  spinner.isIndeterminate = true
  spinner.startAnimation(nil)

  let label = NSTextField(labelWithString: String(localized: .quitClosing))
  label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
  label.textColor = .labelColor

  let stack = NSStackView(views: [spinner, label])
  stack.orientation = .vertical
  stack.spacing = 12
  stack.translatesAutoresizingMaskIntoConstraints = false
  background.addSubview(stack)
  NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: background.centerXAnchor), stack.centerYAnchor.constraint(equalTo: background.centerYAnchor)])
  panel.contentView = background

  let area = (NSApp.mainWindow ?? NSApp.keyWindow)?.frame ?? NSScreen.main?.visibleFrame ?? .zero
  panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
  panel.orderFrontRegardless()
  return panel
}
