import AppKit
import TheseusCore

/// What a native artifact's tab lays over its frame when the artifact does not run: a failed build's errors, each opening its file at
/// its line, or why the helper stopped, with a Restart button.
final class NativeNotice: NSVisualEffectView, NSTextViewDelegate {
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var onRestart: () -> Void = {}
  private let title = NSTextField(labelWithString: "")
  private let text = NSTextView()
  private let scroll = NSScrollView()
  private lazy var restart = NSButton(title: String(localized: .nativeArtifactRestart), target: self, action: #selector(restartClicked(_:)))

  init() {
    super.init(frame: .zero)

    material = .popover
    blendingMode = .withinWindow
    state = .followsWindowActiveState
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    text.isEditable = false
    text.isSelectable = true
    text.drawsBackground = false
    text.textContainerInset = NSSize(width: 0, height: 4)
    text.delegate = self
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    scroll.documentView = text
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true

    // Restart sits beside the heading, since the text below fills the tab's height.
    let heading = NSStackView(views: [title, NSView(), restart])
    let column = NSStackView(views: [heading, scroll])

    heading.orientation = .horizontal
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 10
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    // The far margins give way while the view is still zero-sized, before its first layout.
    let trailing = column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
    let bottom = column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)

    trailing.priority = .defaultHigh
    bottom.priority = .defaultHigh
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20), trailing, column.topAnchor.constraint(equalTo: topAnchor, constant: 20), bottom,
      heading.widthAnchor.constraint(equalTo: column.widthAnchor), scroll.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NativeNotice is built in code") }

  /// One paragraph per error: its file and line as a link, then the message. Without errors to point at, what the compiler printed.
  func show(errors: [CompilerDiagnostic], output: String) {
    let body = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    let lines = NSMutableAttributedString()

    for error in errors {
      if let file = error.file {
        let place = error.line.map { "\(file.lastPathComponent):\($0)" } ?? file.lastPathComponent
        var link = URLComponents(url: file, resolvingAgainstBaseURL: false)

        link?.fragment = error.line.map(String.init)
        lines.append(NSAttributedString(string: place, attributes: [.font: body, .link: link?.url ?? file]))
        lines.append(NSAttributedString(string: "  ", attributes: [.font: body]))
      }

      lines.append(NSAttributedString(string: error.message + "\n", attributes: [.font: body, .foregroundColor: NSColor.labelColor]))
    }

    if errors.isEmpty { lines.append(NSAttributedString(string: output, attributes: [.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), .foregroundColor: NSColor.labelColor])) }

    show(String(localized: .nativeArtifactBuildFailed), lines, restarts: false)
  }

  func show(title: String, detail: String) {
    show(title, NSAttributedString(string: detail, attributes: [.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]), restarts: true)
  }

  private func show(_ heading: String, _ body: NSAttributedString, restarts: Bool) {
    title.stringValue = heading
    text.textStorage?.setAttributedString(body)
    restart.isHidden = !restarts
    isHidden = false
  }

  @objc private func restartClicked(_ sender: Any?) { onRestart() }

  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    guard let url = link as? URL else { return false }

    onOpen(URL(filePath: url.path(percentEncoded: false)), url.fragment().flatMap(Int.init))
    return true
  }
}
