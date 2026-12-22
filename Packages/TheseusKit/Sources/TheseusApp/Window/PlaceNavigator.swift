import AppKit
import TheseusCore

/// Back and Forward through the sidebar rows a window has shown, each with the row selected there: Conversation > Back and Forward,
/// Cmd-[ and Cmd-], and the toolbar's buttons, whose menus list the places in each direction. The window says which row is selected
/// in a place, what a place is called, and how to show one again.
@MainActor
final class PlaceNavigator<Place: Hashable> {
  private var history = PlaceHistory<Place>()
  /// Back or Forward is moving the sidebar, which records no new place.
  private var isTraveling = false
  private let selection: (Place) -> AnyHashable?
  private let title: (Place) -> String
  private let show: (PlaceHistory<Place>.Entry) -> Void

  init(selection: @escaping (Place) -> AnyHashable?, title: @escaping (Place) -> String, show: @escaping (PlaceHistory<Place>.Entry) -> Void) {
    self.selection = selection
    self.title = title
    self.show = show
  }

  var canGoBack: Bool { !history.back.isEmpty }

  var canGoForward: Bool { !history.forward.isEmpty }

  /// The sidebar picked another row: the place left keeps its selection, and the new one becomes the newest.
  func visit(_ place: Place) {
    guard !isTraveling else { return }

    if let left = history.current?.place { history.remember(selection(left)) }

    history.visit(place)
  }

  func goBack() {
    if let position = history.back.first { go(to: position) }
  }

  func goForward() {
    if let position = history.forward.first { go(to: position) }
  }

  /// The places a press on Back or Forward lists, nearest first, each sending `action` to `target` with its position as the tag.
  func menuItems(forward: Bool, target: AnyObject, action: Selector) -> [NSMenuItem] {
    (forward ? history.forward : history.back).map { position in
      let item = NSMenuItem(title: title(history.entries[position].place), action: action, keyEquivalent: "")
      item.target = target
      item.tag = position
      return item
    }
  }

  /// Shows the place at `position` and selects the row selected there when the window left it.
  func go(to position: Int) {
    if let left = history.current?.place { history.remember(selection(left)) }

    guard let entry = history.move(to: position) else { return }

    isTraveling = true
    show(entry)
    isTraveling = false
  }
}
