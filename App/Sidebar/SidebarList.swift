import AppKit

/// Lasts as long as a sidebar list is shown, so observations it owns stop when the list hides, and runs what the list asked to run then.
@MainActor
final class SidebarActivation {
  let kind: SidebarKind
  private var ends: [@MainActor () -> Void] = []

  init(_ kind: SidebarKind) { self.kind = kind }

  /// Runs `end` once the list stops showing.
  func onEnd(_ end: @escaping @MainActor () -> Void) { ends.append(end) }

  isolated deinit {
    for end in ends { end() }
  }
}

/// What a list's filter bar shows besides its text.
struct FilterBarContent {
  /// The + button's title and action, sent to `target` or up the responder chain; nil hides the button.
  var new: (title: String, action: Selector, target: AnyObject?)?
  var sortMenu: NSMenu?
  /// The filter menu and whether a filter is on, read inside `keepCurrent`; nil hides the filter button.
  var filterState: @MainActor () -> (menu: NSMenu, isOn: Bool)? = { nil }
}

/// A list a project window's sidebar shows under its picker.
@MainActor
protocol SidebarList: NSViewController {
  /// The filter bar's text, which narrows the list.
  var query: String { get set }
  /// What the filter bar shows for the list; nil for a list without the bar.
  var barContent: FilterBarContent? { get }
  /// The picker segment's tint, nil for the plain look. It is read inside `keepCurrent`, so the segment follows what it reads.
  var tint: NSColor? { get }
  /// Moves the keyboard into the list.
  func focus()
  /// Starts what the list does while it shows; observations it ties to `activation` end when the list hides.
  func activate(_ activation: SidebarActivation)
}

extension SidebarList {
  var barContent: FilterBarContent? { nil }
  var tint: NSColor? { nil }
}
