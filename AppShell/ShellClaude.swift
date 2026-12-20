import AppKit
import Observation
import SwiftUI

/// The app's way to its Claude panel, which Theseus owns: the toolbar button and menu command that show it, the activation reports
/// that hide it while another app is in front, and the banner for a build that fails outside a turn.
@MainActor @Observable
final class ShellClaude {
  static let shared = ShellClaude()

  /// What Theseus said of the newest sources that do not build, nil while they build or a turn runs.
  var buildProblem: String?

  /// The key window's frame, which Theseus places the panel beside the first time.
  private var keyFrame: NSRect { (NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible })?.frame ?? .zero }

  func start() {
    let center = NotificationCenter.default

    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { ShellClaude.shared.reportActivation() } }
    }
  }

  func reportActivation() {
    let active = NSApp.isActive
    let frame = keyFrame

    ShellConnection.shared.tell { $0.activation(active: active, frame: frame) }
  }

  func showPanel() {
    let frame = keyFrame

    ShellConnection.shared.tell { $0.showPanel(frame: frame) }
  }

  func fixBuild() { ShellConnection.shared.tell { $0.fixBuild() } }
}

/// The toolbar button every app window gets.
struct ShellClaudeButton: View {
  var body: some View {
    Button {
      ShellClaude.shared.showPanel()
    } label: {
      Label(String(localized: .Shell.claude), systemImage: "sparkle")
    }
    .help(String(localized: .Shell.claudeHelp))
  }
}

/// Says the newest sources do not build, with one button that asks Claude to fix them.
struct ShellBuildBanner: View {
  let problem: String

  var body: some View {
    HStack {
      Label(String(localized: .Shell.buildProblem), systemImage: "exclamationmark.triangle.fill")
        .symbolRenderingMode(.multicolor)
        .help(problem)
      Spacer()
      Button(String(localized: .Shell.buildFix)) { ShellClaude.shared.fixBuild() }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.bar)
  }
}
