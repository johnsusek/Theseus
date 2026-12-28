import AppKit
import TheseusCore

/// What an applet's tab lays over its view when the newest build does not run: a failed build's errors, each opening its file at
/// its line, or why nothing can be built or loaded.
final class AppletNotice: NSVisualEffectView, NSTextViewDelegate {
  var onOpen: (URL, Int?) -> Void = { _, _ in }
  var onRestart: () -> Void = {}
  var onApprove: () -> Void = {}
  var onCancel: () -> Void = {}
  private let title = NSTextField(labelWithString: "")
  private let restart = NSButton(title: String(localized: .appletRestart), target: nil, action: nil)
  private let install = NSButton(title: String(localized: .appletInstallTools), target: nil, action: nil)
  private let cancel = NSButton(title: String(localized: .commonCancel), target: nil, action: nil)
  private let approve = NSButton(title: String(localized: .appletApprovalOpen), target: nil, action: nil)
  private let vouch = NSButton(checkboxWithTitle: String(localized: .appletApprovalVouch), target: nil, action: nil)
  private let live = NSButton(checkboxWithTitle: String(localized: .appletApprovalLive), target: nil, action: nil)
  private let text = NSTextView()
  var liveChecked: Bool { !live.isHidden && live.state == .on }
  /// Whether the approval page's checkbox lets Claude read and control the applet.
  var vouchChecked: Bool { !vouch.isHidden && vouch.state == .on }
  private let scroll = NSScrollView()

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

    restart.target = self
    restart.action = #selector(restartClicked)
    restart.isHidden = true
    install.target = self
    install.action = #selector(installClicked)
    install.isHidden = true
    cancel.target = self
    cancel.action = #selector(cancelClicked)
    cancel.isHidden = true
    // No Return equivalent: it would fire while the user types in the prompt of the same window.
    approve.target = self
    approve.action = #selector(approveClicked)
    approve.isHidden = true
    vouch.isHidden = true
    live.isHidden = true

    let heading = NSStackView(views: [title, restart, install, cancel, approve])
    let column = NSStackView(views: [heading, vouch, live, scroll])

    heading.spacing = 12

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
      scroll.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AppletNotice is built in code") }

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

    show(String(localized: .appletBuildFailed), lines)
  }

  /// A heading over a detail line, with a Restart button beside the heading when `restartable`.
  func show(title: String, detail: String, restartable: Bool = false) {
    show(title, NSAttributedString(string: detail, attributes: [.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]), restartable: restartable)
  }

  /// The approval page: a line per capability, then why Theseus asks and the folder, beside Cancel and Open. With `vouch`, a checkbox
  /// starting in that state lets Claude read and control the applet.
  func showApproval(name: String, lines: [String], reason: String, folder: String, canOpen: Bool, vouch checked: Bool?) {
    let body = NSMutableAttributedString(string: lines.joined(separator: "\n") + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor])

    body.append(NSAttributedString(string: reason + "\n", attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
    body.append(NSAttributedString(string: folder, attributes: [.font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]))
    show(String(localized: .appletApprovalTitle(name: name)), body, approvable: canOpen, cancellable: true)
    vouch.state = checked == true ? .on : .off
    vouch.isHidden = checked == nil
    live.state = .off
    live.isHidden = !canOpen
  }

  /// Missing developer tools, beside the button that opens Apple's installer.
  func showToolsMissing() {
    show(AppletBuildResult.toolsMissingTitle, NSAttributedString(string: AppletBuildResult.toolsMissingDetail, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
    install.isHidden = false
  }

  @objc private func restartClicked() { onRestart() }

  @objc private func installClicked() { Task { await AppletBuilds.installDeveloperTools() } }

  @objc private func approveClicked() { onApprove() }

  @objc private func cancelClicked() { onCancel() }

  private func show(_ heading: String, _ body: NSAttributedString, restartable: Bool = false, approvable: Bool = false, cancellable: Bool = false) {
    title.stringValue = heading
    restart.isHidden = !restartable
    install.isHidden = true
    approve.isHidden = !approvable
    cancel.isHidden = !cancellable
    vouch.isHidden = true
    live.isHidden = true
    text.textStorage?.setAttributedString(body)
    isHidden = false
  }

  func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
    guard let url = link as? URL else { return false }

    onOpen(URL(filePath: url.path(percentEncoded: false)), url.fragment().flatMap(Int.init))
    return true
  }
}
