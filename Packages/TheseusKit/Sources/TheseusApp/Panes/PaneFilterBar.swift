import AppKit

/// One segmented control of a section's filter bar. The first option is the default.
struct PaneFilter {
  struct Option {
    let value: String
    let title: String
    /// The SF Symbol before the title.
    var symbol: String?
  }

  let id: String
  /// What the control picks, for VoiceOver.
  let label: String
  var options: [Option]
  /// Sits at the bar's trailing end.
  var isTrailing = false
}

/// The strip above a section's table: small stock controls that narrow only that section's rows. Text filtering stays in the window's
/// search field. The window keeps the picks with its other view state.
final class PaneFilterBar: NSViewController {
  private var filters: [String: PaneFilter] = [:]
  private let order: [PaneFilter]
  private var controls: [String: NSSegmentedControl] = [:]
  private var picks: [String: String] = [:]
  /// Set before the controls exist as well as after, so the view picks them up when it loads.
  private var tips: [String: String] = [:]
  private var disabled: Set<String> = []
  /// A pick changed; the pane lists its rows again.
  var onChange: () -> Void = {}
  /// A pick changed; the window keeps the picks.
  var onStore: ([String: String]) -> Void = { _ in }
  /// The pane's own controls at the bar's trailing end, set before the view loads.
  var trailingViews: [NSView] = []

  init(_ filters: [PaneFilter]) {
    order = filters
    self.filters = Dictionary(filters.map { ($0.id, $0) }) { first, _ in first }
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PaneFilterBar is built in code") }

  override func loadView() {
    let stack = NSStackView()
    let separator = NSBox()
    let container = NSView()
    stack.orientation = .horizontal
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    stack.translatesAutoresizingMaskIntoConstraints = false
    separator.boxType = .separator
    separator.translatesAutoresizingMaskIntoConstraints = false

    for filter in order {
      let control = makeControl(filter)
      controls[filter.id] = control
      stack.addView(control, in: filter.isTrailing ? .trailing : .leading)
      show(filter.id)
    }

    for view in trailingViews { stack.addView(view, in: .trailing) }

    container.addSubview(stack)
    container.addSubview(separator)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      separator.topAnchor.constraint(equalTo: stack.bottomAnchor),
      separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: container.bottomAnchor)
    ])
    view = container
  }

  /// The option picked for `id`: the stored pick while the control still offers it, else the first option.
  func value(_ id: String) -> String {
    guard let filter = filters[id] else { return "" }

    let picked = picks[id]
    return filter.options.first { $0.value == picked }?.value ?? filter.options.first?.value ?? ""
  }

  /// The picks the window kept, shown without storing them again.
  func restore(_ picks: [String: String]) {
    self.picks = picks

    for id in filters.keys { show(id) }

    onChange()
  }

  /// Offers other options in `id`'s segments, keeping the pick while it is still offered.
  func setOptions(_ id: String, _ options: [PaneFilter.Option]) {
    guard filters[id]?.options.map(\.value) != options.map(\.value) else { return }

    filters[id]?.options = options

    if let control = controls[id] { fill(control, options) }

    show(id)
  }

  func setEnabled(_ id: String, _ isEnabled: Bool) {
    if isEnabled { disabled.remove(id) } else { disabled.insert(id) }

    controls[id]?.isEnabled = isEnabled
  }

  func setTip(_ id: String, _ tip: String?) {
    tips[id] = tip
    controls[id]?.toolTip = tip
  }

  private func makeControl(_ filter: PaneFilter) -> NSSegmentedControl {
    let control = NSSegmentedControl()
    control.trackingMode = .selectOne
    control.controlSize = .small
    control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    control.target = self
    control.action = #selector(picked(_:))
    control.identifier = NSUserInterfaceItemIdentifier(filter.id)
    control.setAccessibilityLabel(filter.label)
    control.toolTip = tips[filter.id]
    control.isEnabled = !disabled.contains(filter.id)
    fill(control, filter.options)
    return control
  }

  private func fill(_ control: NSSegmentedControl, _ options: [PaneFilter.Option]) {
    control.segmentCount = options.count

    for (index, option) in options.enumerated() {
      control.setLabel(option.title, forSegment: index)
      control.setImage(option.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }, forSegment: index)
    }
  }

  /// Selects the control's option for the current pick.
  private func show(_ id: String) {
    guard let filter = filters[id], let index = filter.options.firstIndex(where: { $0.value == value(id) }) else { return }

    controls[id]?.selectedSegment = index
  }

  @objc private func picked(_ sender: NSSegmentedControl) {
    guard let id = sender.identifier?.rawValue, let filter = filters[id] else { return }

    let index = sender.selectedSegment
    guard filter.options.indices.contains(index) else { return }

    picks[id] = filter.options[index].value
    onStore(picks)
    onChange()
  }
}
