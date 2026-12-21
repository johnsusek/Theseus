import AppKit

/// A 28-point bar under the toolbar holding one `row` of controls from its leading edge. `JumpBar` and `HistoryBar` build on it.
open class AccessoryBar: NSSplitViewItemAccessoryViewController {
  package let row = NSStackView()

  override public init(nibName: NSNib.Name?, bundle: Bundle?) {
    super.init(nibName: nibName, bundle: bundle)
    // The standard insets add a gap above the bar, so its contents sit low.
    automaticallyAppliesContentInsets = false

    // Soft, so the toolbar's fade runs on through the bar instead of stopping at its edge.
    if #available(macOS 26.1, *) { preferredScrollEdgeEffectStyle = .soft }
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("AccessoryBar is built in code") }

  override open func loadView() {
    row.translatesAutoresizingMaskIntoConstraints = false
    let bar = NSView()
    bar.addSubview(row)

    NSLayoutConstraint.activate([
      bar.heightAnchor.constraint(equalToConstant: 28),
      row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
      row.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
      row.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
    ])
    view = bar
  }
}
