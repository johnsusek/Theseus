import AppKit
import SwiftTerm

/// A login shell in a folder, running a command when it is given one. The shell starts once the view is on screen, so it starts at
/// the size it has there.
final class EmbeddedTerminal: LocalProcessTerminalView {
  private let directory: URL
  private let code: String?
  private let onExit: () -> Void
  private var isStarted = false

  init(directory: URL, code: String?, onExit: @escaping () -> Void) {
    self.directory = directory
    self.code = code
    self.onExit = onExit
    super.init(frame: .zero)
    autoresizingMask = [.width, .height]
    setAccessibilityLabel(String(localized: .terminalTitle))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("EmbeddedTerminal is built in code") }

  func start() {
    guard !isStarted else { return }

    isStarted = true
    guard let entry = getpwuid(getuid())?.pointee.pw_shell, entry.pointee != 0 else {
      feed(text: "\r\n\(String(localized: .terminalShellMissing))\r\n")
      return
    }

    let shell = String(cString: entry)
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
    let status = exitCode.map { String(localized: .terminalExited(status: Int($0))) } ?? String(localized: .terminalEnded)
    feed(text: "\r\n\(status)\r\n")
    onExit()
  }

  func close() {
    terminate()
    updateUiClosed()
  }
}
