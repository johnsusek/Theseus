import AppKit

/// The fields for a control's params, in the sheet that runs it with options. `values` holds what the user picked, by param name.
final class ControlParamsForm: NSView, NSTextFieldDelegate {
  private(set) var values: [String: String]
  private(set) var firstField: NSView?
  private let folder: URL
  private var pathFields: [String: NSTextField] = [:]

  init(control: Control, stored: [String: String], folder: URL) {
    values = stored
    self.folder = folder
    super.init(frame: .zero)

    let rows = control.params.map { param -> [NSView] in
      let label = param.title ?? param.name
      let field = field(for: param, label: label, value: stored[param.name] ?? param.default)

      if param.type == .bool { return [NSGridCell.emptyContentView, field] }

      let text = NSTextField(labelWithString: label + ":")
      text.alignment = .right
      return [text, field]
    }
    let grid = NSGridView(views: rows)
    grid.rowAlignment = .firstBaseline
    grid.columnSpacing = 8
    grid.rowSpacing = 8
    grid.column(at: 0).xPlacement = .trailing
    grid.translatesAutoresizingMaskIntoConstraints = false
    addSubview(grid)
    NSLayoutConstraint.activate([
      grid.topAnchor.constraint(equalTo: topAnchor),
      grid.bottomAnchor.constraint(equalTo: bottomAnchor),
      grid.leadingAnchor.constraint(equalTo: leadingAnchor),
      grid.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
    frame.size = fittingSize
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ControlParamsForm is built in code") }

  private func field(for param: Control.Param, label: String, value: String?) -> NSView {
    let identifier = NSUserInterfaceItemIdentifier(param.name)

    switch param.type {
    case .enum:
      let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
      popUp.addItems(withTitles: param.options ?? [])

      if let value { popUp.selectItem(withTitle: value) }

      return prepared(popUp, identifier, label, #selector(picked))
    case .bool:
      let box = NSButton(checkboxWithTitle: label, target: nil, action: nil)
      box.state = value == "true" ? .on : .off
      return prepared(box, identifier, label, #selector(checked))
    case .string:
      return prepared(textField(value), identifier, label, nil)
    case .path:
      let path = prepared(textField(value), identifier, label, nil)
      let choose = prepared(NSButton(title: String(localized: .controlParamChoose), target: nil, action: nil), identifier, String(localized: .controlParamChooseNamed(param: label)), #selector(choose))
      pathFields[param.name] = path as? NSTextField
      return NSStackView(views: [path, choose])
    }
  }

  private func textField(_ value: String?) -> NSTextField {
    let field = NSTextField(string: value ?? "")
    field.delegate = self
    field.lineBreakMode = .byTruncatingMiddle
    field.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
    return field
  }

  private func prepared(_ field: NSControl, _ identifier: NSUserInterfaceItemIdentifier, _ label: String, _ action: Selector?) -> NSControl {
    field.identifier = identifier
    field.setAccessibilityLabel(label)
    field.target = self
    field.action = action
    firstField = firstField ?? field
    return field
  }

  @objc private func picked(_ sender: NSPopUpButton) { values[sender.identifier?.rawValue ?? ""] = sender.titleOfSelectedItem ?? "" }

  @objc private func checked(_ sender: NSButton) { values[sender.identifier?.rawValue ?? ""] = sender.state == .on ? "true" : "false" }

  func controlTextDidChange(_ notification: Notification) {
    guard let field = notification.object as? NSTextField, let name = field.identifier?.rawValue else { return }

    values[name] = field.stringValue
  }

  /// The panel is a sheet on the sheet this form is in.
  @objc private func choose(_ sender: NSButton) {
    guard let name = sender.identifier?.rawValue, let field = pathFields[name], let window else { return }

    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.directoryURL = field.stringValue.isEmpty ? folder : URL(filePath: field.stringValue).deletingLastPathComponent()

    Task {
      guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }

      field.stringValue = url.path
      values[name] = url.path
    }
  }
}
