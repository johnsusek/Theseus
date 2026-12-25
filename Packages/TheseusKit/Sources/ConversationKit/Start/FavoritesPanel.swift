import AppKit
import TheseusCore

extension StartPanel {
  /// The panel of starred prompts, a button for each that sends it, with Rename… and Remove from Favorites in its context menu.
  convenience init(favorites: [FavoritePrompt], send: @escaping (String) -> Void, rename: @escaping (FavoritePrompt) -> Void, remove: @escaping (FavoritePrompt) -> Void) {
    let star = NSImageView(image: NSImage(systemSymbolName: "star", accessibilityDescription: nil) ?? NSImage())
    star.setContentHuggingPriority(.required, for: .horizontal)
    let label = NSTextField(labelWithString: String(localized: .favoritesTitle))
    label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)

    self.init(label: String(localized: .favoritesTitle), header: [star, label, NSView()])

    for favorite in favorites {
      let button = addButton(favorite.title, detail: favorite.text) { send(favorite.text) }
      let menu = NSMenu()
      menu.addItem(menuItem(String(localized: .favoritesRenameMenu)) { rename(favorite) })
      menu.addItem(menuItem(String(localized: .favoritesRemove)) { remove(favorite) })
      button.menu = menu
    }
  }
}
