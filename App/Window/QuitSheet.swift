import AppKit

/// The sheet shown on the front window while quitting waits for the `claude` processes and dev servers to stop.
@MainActor
func showQuitSheet() -> NSWindow? {
  guard let parent = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.orderedWindows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return nil }

  let spinner = NSProgressIndicator()
  spinner.style = .spinning
  spinner.controlSize = .large
  spinner.isIndeterminate = true
  spinner.startAnimation(nil)

  let label = NSTextField(labelWithString: String(localized: .quitClosing))
  label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .semibold)

  let stack = NSStackView(views: [spinner, label])
  stack.orientation = .vertical
  stack.spacing = 12
  stack.edgeInsets = NSEdgeInsets(top: 28, left: 48, bottom: 28, right: 48)

  let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
  sheet.contentView = stack
  sheet.setContentSize(stack.fittingSize)
  parent.beginSheet(sheet)
  sheet.displayIfNeeded()
  return sheet
}
