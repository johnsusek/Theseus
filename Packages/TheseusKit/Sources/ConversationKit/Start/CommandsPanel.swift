import AppKit
import TheseusCore

extension StartPanel {
  /// The panel of the project's bookmarked commands, whose rows `setRows(_:)` fills, with Browse… in the header, which runs `browse`
  /// with itself to anchor a popover.
  convenience init(browse: @escaping (NSButton) -> Void) {
    let symbol = NSImageView(image: NSImage(systemSymbolName: Skill.symbol, accessibilityDescription: nil) ?? NSImage())
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    let label = NSTextField(labelWithString: String(localized: .commandsTitle))
    label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    let button = NSButton(title: String(localized: .commandsBrowse), target: nil, action: nil)
    button.bezelStyle = .accessoryBarAction
    button.setContentHuggingPriority(.required, for: .horizontal)

    self.init(label: String(localized: .commandsTitle), header: [symbol, label, NSView(), button])
    bind(button) { [unowned button] in browse(button) }
  }
}
