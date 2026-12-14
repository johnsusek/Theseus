import AppKit

/// The dark HUD shown while quitting waits for the `claude` processes and dev servers to stop, centered over the front window.
@MainActor
func showQuitOverlay() -> NSPanel {
  let size = NSSize(width: 170, height: 130)
  let radius: CGFloat = 18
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
  // A mask image, unlike a layer corner radius, shapes the window and its shadow from the first frame.
  background.maskImage = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    return true
  }
  background.maskImage?.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
  background.maskImage?.resizingMode = .stretch

  let spinner = NSProgressIndicator()
  spinner.style = .spinning
  spinner.controlSize = .large
  spinner.translatesAutoresizingMaskIntoConstraints = false
  spinner.isIndeterminate = true
  spinner.startAnimation(nil)

  let label = NSTextField(labelWithString: String(localized: .quitClosing))
  label.font = .systemFont(ofSize: 18, weight: .semibold)
  label.textColor = .labelColor

  let stack = NSStackView(views: [spinner, label])
  stack.orientation = .vertical
  stack.spacing = 11
  stack.translatesAutoresizingMaskIntoConstraints = false
  background.addSubview(stack)
  NSLayoutConstraint.activate([spinner.widthAnchor.constraint(equalToConstant: 48), spinner.heightAnchor.constraint(equalToConstant: 48), stack.centerXAnchor.constraint(equalTo: background.centerXAnchor), stack.centerYAnchor.constraint(equalTo: background.centerYAnchor)])
  panel.contentView = background

  let area = (NSApp.mainWindow ?? NSApp.keyWindow)?.frame ?? NSScreen.main?.visibleFrame ?? .zero
  panel.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
  panel.displayIfNeeded()
  panel.orderFrontRegardless()
  return panel
}
