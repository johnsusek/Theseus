import AppKit

/// The Viewer's find bar, under the toolbar while Find is open: a search field, Previous and Next, and Done, like Safari's.
final class ViewerFindBar: NSView, NSSearchFieldDelegate {
  /// Finds the field's text, backwards for Previous.
  var onFind: (String, Bool) -> Void = { _, _ in }
  var onClose: () -> Void = {}
  private let field = NSSearchField()

  var text: String { field.stringValue }

  init() {
    super.init(frame: .zero)

    field.placeholderString = String(localized: .viewerFind)
    field.sendsWholeSearchString = true
    field.delegate = self
    field.target = self
    field.action = #selector(findNext(_:))

    let steps = NSSegmentedControl(images: [NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!, NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!], trackingMode: .momentary, target: self, action: #selector(step(_:)))
    steps.setToolTip(String(localized: .menuFindFindPrevious), forSegment: 0)
    steps.setToolTip(String(localized: .menuFindFindNext), forSegment: 1)
    steps.setAccessibilityLabel(String(localized: .viewerFind))

    let done = NSButton(title: String(localized: .viewerFindDone), target: self, action: #selector(close(_:)))
    let row = NSStackView(views: [field, steps, done])
    row.spacing = 8
    row.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    row.translatesAutoresizingMaskIntoConstraints = false
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let line = NSBox()
    line.boxType = .separator
    line.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    addSubview(line)

    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      line.topAnchor.constraint(equalTo: row.bottomAnchor),
      line.leadingAnchor.constraint(equalTo: leadingAnchor),
      line.trailingAnchor.constraint(equalTo: trailingAnchor),
      line.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerFindBar is built in code") }

  /// Puts the keyboard in the field with its text selected.
  func focus() {
    window?.makeFirstResponder(field)
    field.selectText(nil)
  }

  @objc private func findNext(_ sender: NSSearchField) { onFind(sender.stringValue, NSApp.currentEvent?.modifierFlags.contains(.shift) == true) }

  @objc private func step(_ sender: NSSegmentedControl) { onFind(field.stringValue, sender.selectedSegment == 0) }

  @objc private func close(_ sender: Any?) { onClose() }

  /// Esc closes the bar.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }

    onClose()
    return true
  }
}
