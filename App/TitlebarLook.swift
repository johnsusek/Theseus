#if DEBUG
import AppKit

/// Debug-only: what backs the title bar over the conversation and Viewer, picked from the Debug menu to compare with Safari's toolbar.
/// A look is a tag: 0 for none, 100 plus a material's raw value, or 200 plus a glass style's raw value.
@MainActor @Observable
final class TitlebarLook: NSObject, NSMenuDelegate {
  static let shared = TitlebarLook()
  private static let lookKey = "DebugTitlebarLook"
  private static let withinKey = "DebugTitlebarWithinWindow"
  private static let separatorKey = "DebugTitlebarSeparator"
  private static let materials: [(String, NSVisualEffectView.Material)] = [("Title Bar", .titlebar), ("Header View", .headerView), ("Window Background", .windowBackground), ("Under Window Background", .underWindowBackground), ("Under Page Background", .underPageBackground), ("Content Background", .contentBackground), ("Sidebar", .sidebar), ("Menu", .menu), ("Popover", .popover), ("Sheet", .sheet), ("HUD Window", .hudWindow), ("Full Screen UI", .fullScreenUI), ("Tool Tip", .toolTip), ("Selection", .selection)]
  private static let glasses: [(String, NSGlassEffectView.Style)] = [("Glass", .regular), ("Clear Glass", .clear)]

  var look = UserDefaults.standard.integer(forKey: lookKey) {
    didSet { UserDefaults.standard.set(look, forKey: Self.lookKey) }
  }

  var withinWindow = UserDefaults.standard.bool(forKey: withinKey) {
    didSet { UserDefaults.standard.set(withinWindow, forKey: Self.withinKey) }
  }

  var showsSeparator = UserDefaults.standard.bool(forKey: separatorKey) {
    didSet { UserDefaults.standard.set(showsSeparator, forKey: Self.separatorKey) }
  }

  /// The Debug menu: the looks, then whether a material blends within the window and whether a line runs under the title bar.
  func menuItem() -> NSMenuItem {
    let menu = NSMenu(title: "Debug")
    let looks = NSMenu(title: "Title Bar")
    let looksItem = NSMenuItem(title: looks.title, action: nil, keyEquivalent: "")
    looks.delegate = self
    looks.addItem(pickItem("None", tag: 0))
    looks.addItem(.separator())
    Self.materials.forEach { looks.addItem(pickItem($0.0, tag: 100 + $0.1.rawValue)) }
    looks.addItem(.separator())
    Self.glasses.forEach { looks.addItem(pickItem($0.0, tag: 200 + $0.1.rawValue)) }
    looks.addItem(.separator())
    looks.addItem(toggleItem("Blend Within Window", #selector(toggleWithinWindow(_:))))
    looks.addItem(toggleItem("Separator", #selector(toggleSeparator(_:))))
    looksItem.submenu = looks
    menu.addItem(looksItem)

    let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
    item.submenu = menu
    return item
  }

  private func pickItem(_ title: String, tag: Int) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
    item.target = self
    item.tag = tag
    return item
  }

  private func toggleItem(_ title: String, _ action: Selector) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    return item
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    for item in menu.items {
      if item.action == #selector(pick(_:)) { item.state = item.tag == look ? .on : .off }

      if item.action == #selector(toggleWithinWindow(_:)) { item.state = withinWindow ? .on : .off }

      if item.action == #selector(toggleSeparator(_:)) { item.state = showsSeparator ? .on : .off }
    }
  }

  @objc private func pick(_ sender: NSMenuItem) { look = sender.tag }
  @objc private func toggleWithinWindow(_ sender: NSMenuItem) { withinWindow.toggle() }
  @objc private func toggleSeparator(_ sender: NSMenuItem) { showsSeparator.toggle() }

  /// A fresh view for the current look, or nil for none.
  func makeBacking() -> NSView? {
    if look >= 200, let style = NSGlassEffectView.Style(rawValue: look - 200) {
      let glass = NSGlassEffectView()
      glass.style = style
      glass.cornerRadius = 0
      return glass
    }

    guard look >= 100, let material = NSVisualEffectView.Material(rawValue: look - 100) else { return nil }

    let effect = NSVisualEffectView()
    effect.material = material
    effect.blendingMode = withinWindow ? .withinWindow : .behindWindow
    effect.state = .followsWindowActiveState
    return effect
  }
}

/// Covers the title bar over the conversation and Viewer with the look picked in the Debug menu.
final class TitlebarBacking: NSView {
  private let separator = NSBox()
  private var backing: NSView?

  init() {
    super.init(frame: .zero)
    separator.boxType = .custom
    separator.borderWidth = 0
    separator.fillColor = .separatorColor
    separator.translatesAutoresizingMaskIntoConstraints = false
    addSubview(separator)
    NSLayoutConstraint.activate([
      separator.heightAnchor.constraint(equalToConstant: 1),
      separator.bottomAnchor.constraint(equalTo: bottomAnchor),
      separator.leadingAnchor.constraint(equalTo: leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
    keepCurrent(self) { $0.follow(TitlebarLook.shared) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TitlebarBacking is built in code") }

  /// Clicks pass through to the window's title bar.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func follow(_ settings: TitlebarLook) {
    backing?.removeFromSuperview()
    backing = settings.makeBacking()
    separator.isHidden = !settings.showsSeparator
    isHidden = backing == nil && !settings.showsSeparator
    guard let backing else { return }

    backing.frame = bounds
    backing.autoresizingMask = [.width, .height]
    addSubview(backing, positioned: .below, relativeTo: separator)
  }
}
#endif
