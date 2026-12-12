import AppKit
import TheseusCore

/// A filter bar's filter: a pull-down menu of filters, or one button that turns a single filter on and off.
enum SidebarFilter {
  case menu(NSMenu)
  case toggle(String, Selector)
}

/// The bar under a sidebar list and atop the list popovers: an optional round + button, a search field that narrows the list to names containing
/// its text, then the filter and sort pull-downs and an optional accessory button. The filter symbol fills and takes the accent color while a filter is on.
final class SidebarFilterBar: NSView, NSSearchFieldDelegate {
  var onQuery: (String) -> Void = { _ in }
  /// Commands typed in the field, such as `moveDown:`; true when the list handled one.
  var onCommand: (Selector) -> Bool = { _ in false }
  let field = NSSearchField()
  private let filterButton = TabStopPopUp(frame: .zero, pullsDown: true)
  private let filterToggle = TabStopButton()
  private let sortButton = TabStopPopUp(frame: .zero, pullsDown: true)
  private let accessory = TabStopButton()
  private var newButton: NSButton?
  /// The filter for the list on screen, and whether it is on; nil for a list with no filter.
  private var filterState: () -> (filter: SidebarFilter, isOn: Bool)? = { nil }
  private var followsFilters = false

  /// `title` and `action` are the + button's, left out for nil; a nil `target` sends the action up the responder chain. The controls
  /// sit the prompt's margin above the bottom edge, so their bottoms line up with the prompt field's.
  init(newTitle title: String? = nil, action: Selector? = nil, target: AnyObject? = nil) {
    super.init(frame: .zero)
    field.sendsSearchStringImmediately = true
    field.placeholderString = String(localized: .sidebarFilter)
    field.controlSize = .large
    // The + button matches the field's height, and without these the two meet halfway and the field shrinks.
    field.setContentHuggingPriority(.required, for: .vertical)
    field.setContentCompressionResistancePriority(.required, for: .vertical)
    field.target = self
    field.action = #selector(queryChanged(_:))
    field.delegate = self

    let sortTitle = String(localized: .sidebarSortAndGroup)
    sortButton.toolTip = sortTitle

    for button in [filterButton, filterToggle, sortButton, accessory] {
      button.isBordered = false
      button.imagePosition = .imageOnly
    }

    filterToggle.isHidden = true
    accessory.isHidden = true
    accessory.contentTintColor = .secondaryLabelColor
    let row = NSStackView(views: [field, filterButton, filterToggle, sortButton, accessory])
    row.spacing = 0
    row.setCustomSpacing(8, after: field)
    row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor, constant: ConversationView.promptMargin),
      row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -ConversationView.promptMargin),
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
    guard let title, let action else { return }

    let newButton = TabStopButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: title) ?? NSImage(), target: target, action: action)
    self.newButton = newButton
    newButton.bezelStyle = .circular
    newButton.controlSize = .large
    newButton.toolTip = title
    newButton.translatesAutoresizingMaskIntoConstraints = false
    row.insertArrangedSubview(newButton, at: 0)
    row.setCustomSpacing(8, after: newButton)
    NSLayoutConstraint.activate([
      newButton.heightAnchor.constraint(equalTo: field.heightAnchor),
      newButton.widthAnchor.constraint(equalTo: newButton.heightAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarFilterBar is built in code") }

  /// Points the + button at what the list on screen makes new.
  func setNew(title: String, action: Selector, target: AnyObject?) {
    newButton?.toolTip = title
    newButton?.setAccessibilityLabel(title)
    newButton?.action = action
    newButton?.target = target
  }

  /// Shows the accessory button after the sort pull-down, or hides it for nil. Its action goes up the responder chain.
  func showAccessory(_ button: (image: NSImage, title: String, action: Selector)?) {
    accessory.isHidden = button == nil

    guard let button else { return }

    accessory.image = button.image
    accessory.action = button.action
    accessory.toolTip = button.title
    accessory.setAccessibilityLabel(button.title)
  }

  /// Shows `query`, the sort menu (hidden for nil) and the filter `filterState` gives (hidden for nil). `filterState` is read inside `keepCurrent`,
  /// so the symbol follows every filter it reads.
  func show(query: String, sortMenu: NSMenu?, filterState: @escaping @MainActor () -> (filter: SidebarFilter, isOn: Bool)?) {
    field.stringValue = query
    sortButton.isHidden = sortMenu == nil
    self.filterState = filterState

    if let sortMenu { fill(sortButton, sortMenu, symbol: "arrow.up.arrow.down", color: .secondaryLabelColor, label: String(localized: .sidebarSortAndGroup)) }

    guard !followsFilters else { return tintFilter() }

    followsFilters = true
    keepCurrent(self) { $0.tintFilter() }
  }

  private func tintFilter() {
    guard let state = filterState() else {
      filterButton.isHidden = true
      filterToggle.isHidden = true
      return
    }

    let symbol = state.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    let color: NSColor = state.isOn ? .controlAccentColor : .secondaryLabelColor

    switch state.filter {
    case .menu(let menu):
      filterToggle.isHidden = true
      filterButton.isHidden = false
      fill(filterButton, menu, symbol: symbol, color: color, label: menu.title)
      filterButton.toolTip = menu.title
    case .toggle(let title, let action):
      filterButton.isHidden = true
      filterToggle.isHidden = false
      filterToggle.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.preferringMonochrome()))
      filterToggle.contentTintColor = color
      filterToggle.toolTip = title
      filterToggle.action = action
      filterToggle.setAccessibilityValue(state.isOn)
    }
  }

  /// A pull-down shows its first item, so `menu` gets one more on top holding the symbol.
  private func fill(_ button: NSPopUpButton, _ menu: NSMenu, symbol: String, color: NSColor, label: String) {
    let title = NSMenuItem()
    title.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.preferringMonochrome()))
    menu.insertItem(title, at: 0)
    button.menu = menu
    button.contentTintColor = color
  }

  /// Tab goes from the field through the menus and the + button, then back to the field. For a popover, whose window has no key view
  /// loop of its own.
  func loopKeyViews() {
    var views: [NSView] = [field, filterButton, filterToggle, sortButton, accessory]

    if let newButton { views.append(newButton) }

    for (index, view) in views.enumerated() { view.nextKeyView = views[(index + 1) % views.count] }
  }

  @objc private func queryChanged(_ sender: NSSearchField) { onQuery(sender.stringValue) }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool { onCommand(commandSelector) }
}

/// The bar's buttons take Tab from its field even while keyboard navigation is off in System Settings.
private final class TabStopButton: SymbolButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

private final class TabStopPopUp: NSPopUpButton {
  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}
