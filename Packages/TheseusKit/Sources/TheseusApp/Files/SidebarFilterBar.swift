import AppKit
import ConversationKit
import TheseusCore

/// The bar under a sidebar list and atop a pull-down list: an optional round + button, a search field that narrows the list to names
/// containing its text, then the filter and sort pull-downs. The filter symbol fills and takes the accent color while a filter is on.
final class SidebarFilterBar: NSView, NSSearchFieldDelegate {
  var onQuery: (String) -> Void = { _ in }
  /// Commands typed in the field, such as `moveDown:`; true when the list handled one.
  var onCommand: (Selector) -> Bool = { _ in false }
  let field = NSSearchField()
  /// The size of the field, the + button and an accessory control.
  var controlSize = NSControl.ControlSize.large {
    didSet {
      field.controlSize = controlSize
      newButton?.controlSize = controlSize
      (accessory as? NSControl)?.controlSize = controlSize
    }
  }
  private let filterButton = NSPopUpButton(frame: .zero, pullsDown: true)
  private let sortButton = NSPopUpButton(frame: .zero, pullsDown: true)
  private var newButton: NSButton?
  private let row = NSStackView()
  private var accessory: NSView?
  /// The filter menu for the list on screen, and whether a filter is on; nil for a list with no filter.
  private var filterState: () -> (menu: NSMenu, isOn: Bool)? = { nil }
  private var followsFilters = false

  /// `title` and `action` are the + button's, left out for nil, sent up the responder chain. The controls sit the prompt's margin
  /// above the bottom edge, so their bottoms line up with the prompt field's.
  init(newTitle title: String? = nil, action: Selector? = nil) {
    super.init(frame: .zero)
    field.sendsSearchStringImmediately = true
    field.placeholderString = String(localized: .sidebarFilter)
    field.controlSize = .large
    field.target = self
    field.action = #selector(queryChanged(_:))
    field.delegate = self

    let sortTitle = String(localized: .sidebarSortAndGroup)
    sortButton.toolTip = sortTitle

    for button in [filterButton, sortButton] {
      button.isBordered = false
      button.imagePosition = .imageOnly
    }

    for view in [field, filterButton, sortButton] { row.addArrangedSubview(view) }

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

    let newButton = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: title) ?? NSImage(), target: nil, action: action)
    self.newButton = newButton
    newButton.bezelStyle = .circular
    newButton.controlSize = .large
    newButton.toolTip = withShortcut(title, action)
    row.insertArrangedSubview(newButton, at: 0)
    row.setCustomSpacing(8, after: newButton)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarFilterBar is built in code") }

  /// Points the + button at what the list on screen makes new.
  func setNew(title: String, action: Selector, target: AnyObject?) {
    newButton?.isHidden = false
    newButton?.toolTip = withShortcut(title, action)
    newButton?.setAccessibilityLabel(title)
    newButton?.action = action
    newButton?.target = target
  }

  /// For a list that makes nothing new.
  func hideNew() { newButton?.isHidden = true }

  /// Shows `query`, the sort menu (hidden for nil), `accessory` at the end, and the filter `filterState` gives (hidden for nil).
  /// `filterState` is read inside `keepCurrent`, so the symbol follows every filter it reads.
  func show(query: String, sortMenu: NSMenu?, accessory shown: NSView? = nil, filterState: @escaping @MainActor () -> (menu: NSMenu, isOn: Bool)?) {
    field.stringValue = query
    sortButton.isHidden = sortMenu == nil
    self.filterState = filterState

    if shown !== accessory {
      accessory?.removeFromSuperview()
      accessory = shown

      (shown as? NSControl)?.controlSize = controlSize

      if let shown { row.addArrangedSubview(shown) }
    }

    if let sortMenu { fill(sortButton, sortMenu, symbol: "arrow.up.arrow.down", color: .secondaryLabelColor, label: String(localized: .sidebarSortAndGroup)) }

    guard !followsFilters else { return tintFilter() }

    followsFilters = true
    keepCurrent(self) { $0.tintFilter() }
  }

  private func tintFilter() {
    guard let state = filterState() else {
      filterButton.isHidden = true
      return
    }

    let symbol = state.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    filterButton.isHidden = false
    fill(filterButton, state.menu, symbol: symbol, color: state.isOn ? .controlAccentColor : .secondaryLabelColor, label: state.menu.title)
    filterButton.toolTip = state.menu.title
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
    var views: [NSView] = [field, filterButton, sortButton]

    if let newButton { views.append(newButton) }

    for (index, view) in views.enumerated() { view.nextKeyView = views[(index + 1) % views.count] }
  }

  @objc private func queryChanged(_ sender: NSSearchField) { onQuery(sender.stringValue) }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool { onCommand(commandSelector) }
}
