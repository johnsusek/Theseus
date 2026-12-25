import AppKit
import TheseusCore

extension StartPanel {
  /// The panel of the project's bookmarked commands, a row for each.
  convenience init(commandRows rows: [CommandRow]) {
    let symbol = NSImageView(image: NSImage(systemSymbolName: Skill.symbol, accessibilityDescription: nil) ?? NSImage())
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    let label = NSTextField(labelWithString: String(localized: .commandsTitle))
    label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)

    self.init(label: String(localized: .commandsTitle), header: [symbol, label, NSView()])

    for row in rows { addRow(row) }
  }
}
