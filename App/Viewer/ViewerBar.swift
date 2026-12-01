import AppKit

/// The bar over the Viewer's content, which adapts to what shows: back, forward, reload and the address for a page; the name, and
/// Find for Markdown, for a file. The button that detaches the Viewer is at its trailing end.
final class ViewerBar: NSView, NSTextFieldDelegate, NSSearchFieldDelegate {
  enum Content {
    /// The address field alone, for an index and for an empty Viewer.
    case address
    case page(address: String, canGoBack: Bool, canGoForward: Bool, isLoading: Bool)
    case file(name: String, path: String, isMarkdown: Bool)
  }

  static let height = 36.0

  weak var viewer: Viewer? {
    didSet {
      for button in [back, forward, reload, placement] { button.target = viewer }
    }
  }

  /// Return in the Find field, with whether Shift was down.
  var onFind: (String, Bool) -> Void = { _, _ in }
  /// Esc in a field: back to what is showing.
  var onCancel: () -> Void = {}
  private let back = barButton("chevron.left", String(localized: .menuViewerBack), #selector(Viewer.viewerBack(_:)))
  private let forward = barButton("chevron.right", String(localized: .menuViewerForward), #selector(Viewer.viewerForward(_:)))
  private let reload = barButton("arrow.clockwise", String(localized: .menuViewerReloadPage), #selector(Viewer.reloadViewerPage(_:)))
  private let placement = barButton("macwindow.on.rectangle", String(localized: .menuViewDetachViewer), #selector(Viewer.toggleViewerDetached(_:)))
  private let address = NSTextField()
  private let name = NSTextField(labelWithString: "")
  private let search = NSSearchField()

  var findText: String { search.stringValue }

  init() {
    super.init(frame: .zero)

    let row = NSStackView(views: [back, forward, reload, address, name, search, placement])

    address.placeholderString = String(localized: .viewerAddress)
    address.bezelStyle = .roundedBezel
    address.usesSingleLineMode = true
    address.lineBreakMode = .byTruncatingTail
    address.cell?.isScrollable = true
    address.cell?.sendsActionOnEndEditing = false
    address.target = self
    address.action = #selector(openAddress(_:))
    address.delegate = self
    address.setAccessibilityLabel(String(localized: .viewerAddress))
    address.setContentHuggingPriority(.defaultLow, for: .horizontal)
    address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    name.lineBreakMode = .byTruncatingMiddle
    name.setContentHuggingPriority(.defaultLow, for: .horizontal)
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    search.controlSize = .small
    search.placeholderString = String(localized: .viewerFind)
    search.sendsWholeSearchString = true
    search.delegate = self
    search.target = self
    search.action = #selector(findNext(_:))
    search.widthAnchor.constraint(equalToConstant: 150).isActive = true
    row.orientation = .horizontal
    row.distribution = .fill
    row.spacing = 6
    row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Self.height),
      row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerBar is built in code") }

  /// Shows what the selection can do. An address being typed is left alone, and one that was typed and left goes back to the page's.
  func show(_ content: Content, isAttached: Bool) {
    set(isAttached ? "macwindow.on.rectangle" : "sidebar.right", String(localized: isAttached ? .menuViewDetachViewer : .menuViewAttachViewer), on: placement)

    var isPage = false
    var isFile = false

    switch content {
    case .address:
      if address.currentEditor() == nil { address.stringValue = "" }
    case .page(let shown, let canGoBack, let canGoForward, let isLoading):
      isPage = true
      back.isEnabled = canGoBack
      forward.isEnabled = canGoForward
      set(isLoading ? "xmark" : "arrow.clockwise", String(localized: isLoading ? .menuViewerStopLoading : .menuViewerReloadPage), on: reload)

      if address.currentEditor() == nil { address.stringValue = shown }
    case .file(let file, let path, let isMarkdown):
      isFile = true
      name.stringValue = file
      name.toolTip = path
      search.isHidden = !isMarkdown
    }

    for button in [back, forward, reload] { button.isHidden = !isPage }

    address.isHidden = isFile
    name.isHidden = !isFile

    if !isFile { search.isHidden = true }
  }

  private func set(_ symbol: String, _ label: String, on button: NSButton) {
    guard button.toolTip != label else { return }

    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    button.toolTip = label
    button.setAccessibilityLabel(label)
  }

  func focusAddress() { window?.makeFirstResponder(address) }

  /// False when the file showing has no Find.
  func focusFind() -> Bool {
    guard !search.isHidden else { return false }

    return window?.makeFirstResponder(search) ?? false
  }

  @objc private func openAddress(_ sender: Any?) {
    guard !address.stringValue.allSatisfy(\.isWhitespace) else { return }

    let text = address.stringValue

    // The field takes the page's address once it is no longer being edited.
    window?.makeFirstResponder(nil)
    viewer?.openTyped(text)
    onCancel()
  }

  @objc private func findNext(_ sender: Any?) { onFind(search.stringValue, NSApp.currentEvent?.modifierFlags.contains(.shift) == true) }

  /// Esc puts the page's address back, or leaves Find, and returns to what is showing.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }

    control.abortEditing()
    onCancel()
    return true
  }
}

/// A borderless symbol button for the Viewer's bar.
@MainActor
func barButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
  let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: nil, action: action)

  button.isBordered = false
  button.toolTip = label
  button.setAccessibilityLabel(label)
  button.setContentHuggingPriority(.required, for: .horizontal)
  return button
}
