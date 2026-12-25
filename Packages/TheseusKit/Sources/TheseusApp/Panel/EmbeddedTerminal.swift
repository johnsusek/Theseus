import AppKit
import SwiftTerm

/// A login shell in a folder, running a command when it is given one. The shell starts once the view is on screen, so it starts at
/// the size it has there. On exit it hands over the text the shell left on screen and in scrollback, and its exit status, then asks
/// for a key, which calls `onDismiss`.
final class EmbeddedTerminal: LocalProcessTerminalView {
  private let directory: URL
  private let code: String?
  private let onExit: (_ output: String, _ status: Int32?) -> Void
  var onDismiss: () -> Void = {}
  private var keyMonitor: Any?
  private var isStarted = false
  /// Set by `start` before the view has its size, so the shell starts on the first nonzero size.
  private var startsWhenSized = false
  /// The rows the command's echo fills at the top, left out of the output handed over on exit.
  private var echoRows: [String] = []

  init(directory: URL, code: String?, onExit: @escaping (_ output: String, _ status: Int32?) -> Void) {
    self.directory = directory
    self.code = code
    self.onExit = onExit
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    setAccessibilityLabel(String(localized: .terminalTitle))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("EmbeddedTerminal is built in code") }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)

    if startsWhenSized, newSize.width > 0, newSize.height > 0 { start() }
  }

  func start() {
    guard !isStarted else { return }

    guard frame.width > 0, frame.height > 0 else {
      startsWhenSized = true
      return
    }

    startsWhenSized = false
    isStarted = true
    guard let entry = getpwuid(getuid())?.pointee.pw_shell, entry.pointee != 0 else {
      feed(text: "\r\n\(String(localized: .terminalShellMissing))\r\n")
      return
    }

    let shell = String(cString: entry)

    if let code {
      feed(text: "$ \(code.replacingOccurrences(of: "\n", with: "\r\n"))\r\n")
      let rows = bufferRows()
      echoRows = Array(rows.prefix((rows.lastIndex { !$0.isEmpty } ?? -1) + 1))
    }

    var environment = ProcessInfo.processInfo.environment
    environment["SHELL"] = shell
    environment["TERM"] = "xterm-256color"
    environment["COLORTERM"] = "truecolor"
    environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
    // SwiftTerm's PTY launcher ignores chdir failures. Check the directory before handing control to the login shell.
    let launch = "cd -- \"$1\" || exit; shift; exec -l \"$@\""
    let arguments = ["-pc", launch, "Theseus", directory.path, shell, "-i"] + (code.map { ["-c", $0] } ?? [])
    startProcess(executable: "/bin/bash", args: arguments, environment: environment.map { "\($0.key)=\($0.value)" })
  }

  override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
    super.processTerminated(source, exitCode: exitCode)
    var lines = bufferRows()

    if lines.starts(with: echoRows) { lines.removeFirst(echoRows.count) }

    let output = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    let status = exitCode.map { String(localized: .terminalExited(status: Int($0))) } ?? String(localized: .terminalEnded)
    feed(text: "\r\n\(status) \(String(localized: .terminalPressAnyKey))\r\n")
    onExit(output, exitCode)
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === window, window?.firstResponder === self, event.modifierFlags.isDisjoint(with: .command) else { return event }

      onDismiss()
      return nil
    }
  }

  private func bufferRows() -> [String] {
    String(decoding: getBufferAsData(kind: .normal), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map { String($0.replacing(/\s+$/, with: "")) }
  }

  /// An interactive shell ignores SIGTERM, so it first gets SIGHUP, which ends it and the jobs it started, as closing a Terminal window does.
  func close() {
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }

    keyMonitor = nil
    let shell = process.shellPid

    if shell > 0 { kill(shell, SIGHUP) }

    terminate()
    updateUiClosed()
  }
}
