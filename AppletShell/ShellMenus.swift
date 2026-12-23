import AppKit

/// The applet's menu bar: the applet menu, File, the stock Edit and View menus, Window with the windows the applet declares, and Help. Every
/// command goes to the responder chain.
@MainActor
enum ShellMenus {
  private static let windowsDelegate = WindowsMenuDelegate()
  private static let claudeCommand = ClaudeCommand()
  /// File > Revert To, the newest versions the agent sent.
  static let versions = ShellListMenu(empty: .Shell.menuNoVersions) { id in ShellConnection.shared.tell { $0.revert(to: id) } }
  /// File > Triggers, the applet's triggers, checked while they run on new files.
  static let triggers = ShellListMenu(empty: .Shell.menuNoTriggers) { id in ShellConnection.shared.tell { $0.chooseTrigger(id) } }

  static func install() {
    let name = ShellApplet.name
    let services = NSMenu(title: String(localized: .Shell.menuServices))
    let claude = item(.Shell.menuShowClaude, #selector(ClaudeCommand.show(_:)), "k", [.command, .option])
    claude.target = claudeCommand
    let window = menu(.Shell.menuWindow, [
      item(.Shell.menuMinimize, #selector(NSWindow.performMiniaturize(_:)), "m"),
      item(.Shell.menuZoom, #selector(NSWindow.performZoom(_:))),
      .separator(),
      claude,
      .separator(),
      item(.Shell.menuBringAllToFront, #selector(NSApplication.arrangeInFront(_:)))
    ])
    let help = menu(.Shell.menuHelp, [])
    let find = menu(.Shell.menuFind, [
      item(.Shell.menuFindItem, #selector(NSResponder.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
      item(.Shell.menuFindNext, #selector(NSResponder.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
      item(.Shell.menuFindPrevious, #selector(NSResponder.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)
    ])
    let servicesItem = NSMenuItem(title: services.title, action: nil, keyEquivalent: "")
    let findItem = NSMenuItem(title: find.title, action: nil, keyEquivalent: "")
    let main = NSMenu()

    servicesItem.submenu = services
    findItem.submenu = find
    window.delegate = windowsDelegate
    main.items = [
      menu(name, [
        item(String(localized: .Shell.menuAbout(name: name)), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        .separator(),
        servicesItem,
        .separator(),
        item(String(localized: .Shell.menuHide(name: name)), #selector(NSApplication.hide(_:)), "h"),
        item(.Shell.menuHideOthers, #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
        item(.Shell.menuShowAll, #selector(NSApplication.unhideAllApplications(_:))),
        .separator(),
        item(String(localized: .Shell.menuQuit(name: name)), #selector(NSApplication.terminate(_:)), "q")
      ]),
      menu(.Shell.menuFile, [
        item(.Shell.menuClose, #selector(NSWindow.performClose(_:)), "w"),
        .separator(),
        versions.item(.Shell.menuRevertTo),
        triggers.item(.Shell.menuTriggers)
      ]),
      menu(.Shell.menuEdit, [
        item(.Shell.menuUndo, Selector(("undo:")), "z"),
        item(.Shell.menuRedo, Selector(("redo:")), "z", [.command, .shift]),
        .separator(),
        item(.Shell.menuCut, #selector(NSText.cut(_:)), "x"),
        item(.Shell.menuCopy, #selector(NSText.copy(_:)), "c"),
        item(.Shell.menuPaste, #selector(NSText.paste(_:)), "v"),
        item(.Shell.menuDelete, #selector(NSText.delete(_:))),
        item(.Shell.menuSelectAll, #selector(NSText.selectAll(_:)), "a"),
        .separator(),
        findItem
      ]),
      menu(.Shell.menuView, [
        item(.Shell.menuShowToolbar, #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]),
        item(.Shell.menuCustomizeToolbar, #selector(NSWindow.runToolbarCustomizationPalette(_:))),
        .separator(),
        item(.Shell.menuShowSidebar, #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
        item(.Shell.menuEnterFullScreen, #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
      ]),
      window,
      help
    ].map { menu in
      let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
      item.submenu = menu
      return item
    }

    NSApp.mainMenu = main
    NSApp.servicesMenu = services
    NSApp.windowsMenu = window
    NSApp.helpMenu = help
  }

  private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
    let menu = NSMenu(title: title)
    menu.items = items
    return menu
  }

  private static func menu(_ title: LocalizedStringResource, _ items: [NSMenuItem]) -> NSMenu { menu(String(localized: title), items) }

  private static func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    item.tag = tag
    return item
  }

  private static func item(_ title: LocalizedStringResource, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
    item(String(localized: title), action, key, modifiers, tag: tag)
  }
}

/// A submenu of items the agent sends, each sending its id back when chosen. With none, it shows one disabled item saying so.
@MainActor
final class ShellListMenu: NSObject, NSMenuDelegate {
  var items: [ShellMenuItem] = []
  private let empty: LocalizedStringResource
  private let choose: (String) -> Void

  init(empty: LocalizedStringResource, choose: @escaping (String) -> Void) {
    self.empty = empty
    self.choose = choose
  }

  /// The File menu's item that opens the submenu.
  func item(_ title: LocalizedStringResource) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: nil, keyEquivalent: "")
    let menu = NSMenu(title: item.title)

    menu.autoenablesItems = false
    menu.delegate = self
    item.submenu = menu
    return item
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard !items.isEmpty else {
      let item = NSMenuItem(title: String(localized: empty), action: nil, keyEquivalent: "")

      item.isEnabled = false
      menu.items = [item]
      return
    }

    menu.items = items.map { entry in
      let item = NSMenuItem(title: entry.title, action: #selector(chosen(_:)), keyEquivalent: "")

      item.target = self
      item.representedObject = entry.id
      item.subtitle = entry.subtitle
      item.toolTip = entry.help
      item.state = entry.isOn ? .on : .off
      item.isEnabled = entry.isEnabled
      return item
    }
  }

  @objc private func chosen(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }

    choose(id)
  }
}

/// Window > Show Claude, the toolbar button's command.
@MainActor
private final class ClaudeCommand: NSObject {
  @objc func show(_ sender: Any?) { ShellClaude.shared.showPanel() }
}

/// Lists the windows the applet declares and has not opened above the windows AppKit lists, each opening its window.
@MainActor
private final class WindowsMenuDelegate: NSObject, NSMenuDelegate {
  private static let tag = 7_301

  func menuNeedsUpdate(_ menu: NSMenu) {
    for item in menu.items where item.tag == Self.tag { menu.removeItem(item) }

    let closed = ShellWindows.shared.declared.filter { !ShellWindows.shared.isOpen($0.id) }
    guard let anchor = menu.items.firstIndex(where: { $0.action == #selector(NSApplication.arrangeInFront(_:)) }), !closed.isEmpty else { return }

    let separator = NSMenuItem.separator()
    separator.tag = Self.tag
    menu.insertItem(separator, at: anchor + 1)

    for (offset, entry) in closed.enumerated() {
      let item = NSMenuItem(title: entry.title.isEmpty ? ShellApplet.name : entry.title, action: #selector(open(_:)), keyEquivalent: "")
      item.target = self
      item.tag = Self.tag
      item.representedObject = entry.id
      menu.insertItem(item, at: anchor + 2 + offset)
    }
  }

  @objc func open(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }

    do {
      try ShellWindows.shared.open(id: id)
    } catch {
      ShellConnection.shared.note("Window \(id) did not open: \(error)")
    }
  }
}
