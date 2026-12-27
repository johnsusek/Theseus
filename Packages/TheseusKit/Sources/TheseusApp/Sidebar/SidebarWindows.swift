import AppKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// With Single Window Mode off: a window for each sidebar list, in place of the project windows' sidebar columns. They are app-wide and
/// show the lists of the project window that was main last. Any other window becoming main, such as Projects or Settings, changes nothing;
/// with no project window open they are empty under a watermark.
@MainActor
final class SidebarWindows {
  private static let shownKey = "SidebarWindowShown"

  /// The lists show here, not in the project windows' columns.
  private(set) var isEnabled = !GeneralSettings.shared.singleWindow
  /// The lists whose windows are open, which come back open at launch.
  private var open = SidebarOpenLists(kinds: Set((AppSettings.shared.read(.sidebarOpenLists) ?? [SidebarKind.sessions.rawValue]).compactMap(SidebarKind.init(rawValue:))), isShown: UserDefaults.standard.object(forKey: SidebarWindows.shownKey) as? Bool ?? true) {
    didSet {
      AppSettings.shared.write(open.kinds.map(\.rawValue).sorted(), .sidebarOpenLists)
      UserDefaults.standard.set(open.isShown, forKey: Self.shownKey)
    }
  }
  var isShown: Bool { !shown.isEmpty }
  /// The lists on screen: the open ones, without Run while the followed project was made by name alone.
  private var shown: Set<SidebarKind> { followed?.split.state.isFolderless == true ? open.shown.subtracting([.run]) : open.shown }
  /// The project window whose lists the windows hold, nil with no project window open.
  private(set) weak var followed: ProjectWindowController?
  /// The windows opened since launch.
  private var windows: [SidebarKind: SidebarListWindow] = [:]
  /// The open project windows, whose columns give up or take back their sidebars as the option changes.
  private let hosts: () -> [ProjectWindowController]

  init(hosts: @escaping () -> [ProjectWindowController]) { self.hosts = hosts }

  /// Takes the lists of `host`, or empties the windows for nil.
  func follow(_ host: ProjectWindowController?) {
    guard host !== followed else { return }

    followed = host
    place()
  }

  /// Puts the followed lists in their windows, and opens and closes the windows to match. Open windows keep their order.
  private func place() {
    for kind in SidebarKind.allCases {
      guard isEnabled, shown.contains(kind) else {
        windows[kind]?.release()
        continue
      }

      // The rightmost window is the end of the cascade, so a new one never lands on another.
      let window = windows[kind] ?? SidebarListWindow(kind, sidebars: self, neighbor: windows.values.compactMap(\.window).max { $0.frame.minX < $1.frame.minX })
      windows[kind] = window
      window.show(followed)
    }
  }

  /// Opens `kind`'s window in front, with the keyboard when `takesKeyboard`.
  func reveal(_ kind: SidebarKind, takesKeyboard: Bool) {
    open.open(kind)
    place()

    if takesKeyboard { windows[kind]?.window?.makeKeyAndOrderFront(nil) } else { bringForward([kind]) }
  }

  func close(_ kind: SidebarKind) {
    open.close(kind)
    place()
  }

  /// View > Show Sidebar: closes every list's window, or opens the same ones again.
  func toggle() {
    if isShown { open.hide() } else { open.show(or: .sessions) }

    // Run alone was open, which the followed project does not show.
    if open.isShown, shown.isEmpty { open.open(.sessions) }

    place()
    bringForward()
  }

  /// Showing a sidebar, and launch, bring the windows in front of the project windows.
  func bringForward() { bringForward(shown) }

  private func bringForward(_ kinds: Set<SidebarKind>) {
    guard isEnabled, NSApp.isActive else { return }

    for kind in kinds { windows[kind]?.window?.orderFront(nil) }
  }

  /// The window here that has the keyboard and shows a list of `host`'s. A pick there keeps the keyboard while the conversation changes
  /// in the followed window.
  func keyWindow(for host: ProjectWindowController) -> NSWindow? {
    guard followed === host else { return nil }

    return windows.values.first { $0.window?.isKeyWindow == true }?.window
  }

  /// Moves the lists between the project windows' columns and these windows as Single Window Mode turns on or off. The front window's
  /// sidebar stays open or closed as it was.
  func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }

    if isEnabled {
      followed?.split.showsSidebarPanel = isShown
    } else if let followed, let container = followed.split.container {
      if followed.split.isSidebarShown { open.show(or: container.kind) } else { open.hide() }

      if container.holds(followed.window?.firstResponder) { followed.window?.makeFirstResponder(followed.current?.focusView) }
    }

    isEnabled = enabled

    // The windows give up their lists before the columns take them, and the columns before the windows.
    if !enabled { place() }

    for host in hosts() { host.split.placeSidebar() }

    if enabled { place() }
  }
}
