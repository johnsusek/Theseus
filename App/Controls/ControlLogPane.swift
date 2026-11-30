import AppKit

/// The pane under the conversation that shows one control's output: a pop-up of the controls that have run, buttons that open the log
/// file and hide the pane, and the run's last lines, selectable and following new output while scrolled to the end.
final class ControlLogPane: NSView {
  private unowned let controls: WindowControls
  private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
  private let scroll = NSTextView.scrollableTextView()
  private var listed: [Control] = []
  private var text: NSTextView { scroll.documentView as! NSTextView }

  init(controls: WindowControls) {
    self.controls = controls
    super.init(frame: .zero)
    picker.isBordered = false
    picker.controlSize = .small
    picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    picker.target = self
    picker.action = #selector(pick)
    picker.setAccessibilityLabel(String(localized: .controlLogPicker))
    text.isEditable = false
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    text.textContainerInset = NSSize(width: 4, height: 6)
    text.setAccessibilityLabel(String(localized: .controlLogOutput))
    scroll.hasHorizontalScroller = false
    scroll.borderType = .noBorder

    let header = NSStackView(views: [picker])
    header.addView(button("arrow.up.forward.square", String(localized: .controlLogOpenFile), #selector(openFile)), in: .trailing)
    header.addView(button("xmark", String(localized: .controlHideLog), #selector(hide)), in: .trailing)
    header.spacing = 2
    header.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)

    for view in [header, scroll] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: topAnchor),
      header.leadingAnchor.constraint(equalTo: leadingAnchor),
      header.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    keepCurrent(self) { $0.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ControlLogPane is built in code") }

  private func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: self, action: action)
    button.bezelStyle = .accessoryBarAction
    button.showsBorderOnlyWhileMouseInside = true
    button.controlSize = .small
    button.toolTip = title
    return button
  }

  /// Reads the log only while the pane shows.
  private func refresh() {
    guard controls.showsLog, let project = controls.project, let id = controls.logged else { return }

    let ran = project.controls.filter { project.runs[$0.id] != nil }

    if ran != listed {
      listed = ran
      picker.removeAllItems()

      for control in ran {
        picker.addItem(withTitle: control.title)
        picker.lastItem?.representedObject = control.id
      }
    }

    picker.selectItem(at: ran.firstIndex { $0.id == id } ?? -1)
    show(project.runs[id].map { project.output(of: $0, lines: 500) } ?? "")
  }

  private func show(_ output: String) {
    guard text.string != output else { return }

    let followsEnd = scroll.contentView.bounds.maxY >= text.frame.maxY - 4
    text.string = output

    if followsEnd { text.scrollToEndOfDocument(nil) }
  }

  @objc private func pick() {
    if let id = picker.selectedItem?.representedObject as? String { controls.showLog(id) }
  }

  @objc private func openFile() {
    guard let project = controls.project, let id = controls.logged else { return }

    NSWorkspace.shared.open(project.latestLog(id))
  }

  @objc private func hide() { controls.toggleControlLog(nil) }
}
