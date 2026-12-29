import AppKit

/// Lasts as long as a sidebar list is shown, so observations it owns stop when the list hides.
@MainActor
final class SidebarActivation {}

/// What a list's filter bar shows besides its text.
struct FilterBarContent {
  /// The + button's title and action, sent to `target` or up the responder chain; nil hides the button.
  var new: (title: String, action: Selector, target: AnyObject?)?
  var sortMenu: NSMenu?
  /// A control at the bar's end, such as a view switch; nil for none.
  var accessory: NSView?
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
  /// Moves the keyboard into the list.
  func focus()
  /// Starts what the list does while it shows; observations it ties to `activation` end when the list hides.
  func activate(_ activation: SidebarActivation)
}

extension SidebarList {
  var barContent: FilterBarContent? { nil }
}
